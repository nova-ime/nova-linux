#include "font-support.h"
#include "panel-interface.h"
#include "phrases.h"
#include "rime-runtime.h"
#include "voice.h"

#include <algorithm>
#include <charconv>
#include <cctype>
#include <cstddef>
#include <cstdlib>
#include <cstdint>
#include <filesystem>
#include <fcntl.h>
#include <unistd.h>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include <fcitx-utils/capabilityflags.h>
#include <fcitx-utils/event.h>
#include <fcitx-utils/key.h>
#include <fcitx-utils/log.h>
#include <fcitx-utils/misc.h>
#include <fcitx-utils/standardpath.h>
#include <fcitx-utils/utf8.h>
#include <fcitx/action.h>
#include <fcitx/addonfactory.h>
#include <fcitx/addonmanager.h>
#include <fcitx/event.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputcontextmanager.h>
#include <fcitx/inputcontextproperty.h>
#include <fcitx/inputmethodengine.h>
#include <fcitx/inputmethodentry.h>
#include <fcitx/inputpanel.h>
#include <fcitx/instance.h>
#include <fcitx/statusarea.h>
#include <fcitx/surroundingtext.h>
#include <notifications_public.h>
#include <nova_ui_rime.h>
#include <yaml-cpp/yaml.h>

namespace nova {
namespace {

using namespace fcitx;


constexpr int rimeReleaseMask = 1 << 30;

std::filesystem::path sharedData() {
    auto schema = StandardPath::global().locate(StandardPath::Type::PkgData,
                                                "nova-data/nova.schema.yaml");
    if (schema.empty()) {
        throw std::runtime_error("Nova 的共享方案目录无法找到");
    }
    return std::filesystem::canonical(schema).parent_path();
}

std::filesystem::path userData() {
    return std::filesystem::path(StandardPath::global().userDirectory(StandardPath::Type::PkgData)) /
           "nova";
}

bool privateApp(std::string program) {
    program = std::filesystem::path(program).filename().string();
    std::transform(program.begin(), program.end(), program.begin(),
                   [](unsigned char c) { return std::tolower(c); });
    static constexpr std::string_view managers[] = {
        "1password", "com.1password.1password", "bitwarden", "com.bitwarden.desktop",
        "keepass", "keepass2", "keepassxc", "org.keepassxc.keepassxc",
        "org.gnome.world.secrets", "seahorse", "kwalletmanager5", "kwalletmanager"};
    return std::find(std::begin(managers), std::end(managers), program) != std::end(managers);
}

// Conversion belongs at the display boundary. Rime converts commits itself and
// retains simplified text for ranking, learning and continuation of a clause.
std::string outputText(RimeApi &api, RimeSessionId session, const char *raw) {
    std::unique_ptr<char, decltype(&std::free)> text(
        nova_ui_rime_output(&api, session, raw), std::free);
    return text ? text.get() : (raw ? raw : "");
}

void syncSurrounding(RimeApi &api, RimeSessionId session, InputContext *ic) {
    if (!ic->capabilityFlags().test(CapabilityFlag::SurroundingText) || privateApp(ic->program())) {
        return;
    }
    const auto &around = ic->surroundingText();
    if (!around.isValid()) {
        return;
    }
    const auto cursor = std::min(around.cursor(), around.anchor());
    if (!cursor) {
        api.set_property(session, "nova_lm_surrounding", "-");
        return;
    }
    const auto &text = around.text();
    const auto begin = cursor > 500 ? cursor - 500 : 0;
    std::string prefix = begin ? "\x1e" : "";
    prefix.append(utf8::nextNChar(text.begin(), begin), utf8::nextNChar(text.begin(), cursor));
    api.set_property(session, "nova_lm_surrounding", prefix.c_str());
}

class State final : public InputContextProperty {
public:
    explicit State(RimeApi &api) : api_(api) {}
    ~State() override {
        if (session) {
            api_.destroy_session(session);
        }
    }

    RimeSessionId session = 0;
    std::size_t settingsRevision = 0;
    std::string layout;
    PhraseDraft phrase;
    std::shared_ptr<const NovaUIContent> content;
    std::unique_ptr<EventSourceTime> idleTimer;

private:
    RimeApi &api_;
};

class Nova;

class Candidate final : public CandidateWord {
public:
    Candidate(Nova &engine, const RimeCandidate &candidate, int index, std::string text)
        : CandidateWord(Text(text)), engine_(engine), index_(index) {
        if (candidate.comment) {
            setComment(Text(candidate.comment));
        }
    }
    void select(InputContext *ic) const override;

private:
    Nova &engine_;
    int index_;
};

std::string candidateLabel(const RimeContext &context, int index) {
    const auto &menu = context.menu;
    if (RIME_STRUCT_HAS_MEMBER(context, context.select_labels) &&
        context.select_labels && index < menu.page_size &&
        context.select_labels[index]) {
        return context.select_labels[index];
    }
    const std::string_view keys = menu.select_keys ? menu.select_keys : "";
    if (static_cast<std::size_t>(index) < keys.size()) {
        return std::string(1, keys[index]);
    }
    return std::to_string((index + 1) % 10);
}

class CandidatePage final : public CandidateList, public PageableCandidateList {
public:
    CandidatePage(Nova &engine, InputContext *ic, const RimeContext &context,
                  RimeApi &api, RimeSessionId session)
        : engine_(engine), ic_(ic), page_(context.menu.page_no),
          last_(context.menu.is_last_page),
          cursor_(context.menu.highlighted_candidate_index) {
        setPageable(this);
        for (int i = 0; i < context.menu.num_candidates; ++i) {
            const auto &candidate = context.menu.candidates[i];
            words_.push_back(std::make_unique<Candidate>(
                engine, candidate, i, outputText(api, session, candidate.text)));
            labels_.emplace_back(candidateLabel(context, i) + " ");
        }
    }

    const Text &label(int index) const override { return labels_.at(index); }
    const CandidateWord &candidate(int index) const override { return *words_.at(index); }
    int size() const override { return static_cast<int>(words_.size()); }
    int cursorIndex() const override { return cursor_; }
    CandidateLayoutHint layoutHint() const override { return CandidateLayoutHint::NotSet; }
    bool hasPrev() const override { return page_ > 0; }
    bool hasNext() const override { return !last_; }
    bool usedNextBefore() const override { return hasPrev(); }
    int currentPage() const override { return page_; }
    void prev() override;
    void next() override;

private:
    Nova &engine_;
    InputContext *ic_;
    int page_;
    bool last_;
    int cursor_;
    std::vector<std::unique_ptr<Candidate>> words_;
    std::vector<Text> labels_;
};

int utf16Position(std::string_view text, int byte) {
    int position = 0;
    const auto end = std::clamp(byte, 0, static_cast<int>(text.size()));
    for (int i = 0; i < end; ++i) {
        const auto c = static_cast<unsigned char>(text[i]);
        if ((c & 0xc0) != 0x80) {
            position += c >= 0xf0 ? 2 : 1;
        }
    }
    return position;
}

std::shared_ptr<const NovaUIContent> makeContent(RimeApi &api, RimeSessionId session,
                                                  const RimeContext &context) {
    if (!context.composition.length && !context.menu.num_candidates) {
        return {};
    }

    std::vector<std::string> labels;
    std::vector<const char *> labelPointers, texts, comments;
    for (int i = 0; i < context.menu.num_candidates; ++i) {
        labels.push_back(candidateLabel(context, i));
        texts.push_back(context.menu.candidates[i].text);
        comments.push_back(context.menu.candidates[i].comment);
    }
    for (const auto &label : labels) {
        labelPointers.push_back(label.c_str());
    }

    const std::string_view preedit = context.composition.preedit
                                   ? context.composition.preedit : "";
    NovaUIAssembleInput input{};
    input.page_no = context.menu.page_no;
    input.highlighted = context.menu.highlighted_candidate_index;
    input.num_candidates = context.menu.num_candidates;
    input.preedit = context.composition.preedit;
    input.sel_location = utf16Position(preedit, context.composition.sel_start);
    input.sel_length = utf16Position(preedit, context.composition.sel_end) -
                       input.sel_location;
    input.count = context.menu.num_candidates;
    input.texts = texts.data();
    input.comments = comments.data();
    input.labels = labelPointers.data();
    input.label_count = static_cast<int>(labels.size());
    std::shared_ptr<NovaUIContentHandle> owner(
        nova_ui_rime_assemble(&api, session, &input), nova_ui_content_free);
    const auto *view = owner ? nova_ui_content_view(owner.get()) : nullptr;
    return {std::move(owner), view};
}

class Nova final : public InputMethodEngineV2 {
public:
    explicit Nova(Instance *instance)
        : instance_(instance), auxBuild_(initialAuxBuild()), runtime_(sharedData(), userData(), auxBuild_),
          api_(runtime_.api()), stateFactory_([this](InputContext &) {
              return new State(api_);
          }),
          voice_(instance->eventLoop(), userData().parent_path() / "nova-tools/nova-voice",
                 [this](InputContext *ic) { return allowVoice(ic); },
                 [this](InputContext *ic, const std::string &text, bool complete) {
                     voiceResult(ic, text, complete);
                 }) {
        instance_->inputContextManager().registerProperty("nova-state", &stateFactory_);
        api_.start_maintenance(False);
        settingsAction_.setShortText("Nova 星语设置");
        settingsAction_.setIcon("fcitx-nova");
        settingsAction_.registerAction("nova-settings", &instance_->userInterfaceManager());
        settingsAction_.connect<SimpleAction::Activated>([this](InputContext *) {
            startProcess({(userData().parent_path() / "nova-tools/nova-settings").string()});
        });
        capability_ = instance_->watchEvent(EventType::InputContextCapabilityChanged,
                                              EventWatcherPhase::Default, [this](Event &event) {
            auto *ic = static_cast<InputContextEvent &>(event).inputContext();
            if (sensitive(ic)) {
                clear(ic);
            }
        });
        focusOut_ = instance_->watchEvent(EventType::InputContextFocusOut,
                                           EventWatcherPhase::Default, [this](Event &event) {
            auto *ic = static_cast<InputContextEvent &>(event).inputContext();
            clear(ic);
        });
    }

    ~Nova() override {
        capability_.reset();
        focusOut_.reset();
        stateFactory_.unregister();
    }

    void activate(const InputMethodEntry &entry, InputContextEvent &event) override {
        auto *ic = event.inputContext();
        ic->statusArea().addAction(StatusGroup::InputMethod, &settingsAction_);
        if (!sensitive(ic)) {
            const auto session = ensureSession(ic, entry.uniqueName() == "nova");
            if (session && event.type() == EventType::InputContextSwitchInputMethod &&
                static_cast<InputContextSwitchInputMethodEvent &>(event).reason() ==
                    InputMethodSwitchedReason::AltTrigger) {
                // Fcitx's temporary switch already provides the English
                // keyboard. Returning to Nova should select Chinese input.
                api_.set_option(session, "ascii_mode", False);
            }
        }
    }

    void deactivate(const InputMethodEntry &, InputContextEvent &event) override {
        auto *ic = event.inputContext();
        ic->statusArea().removeAction(&settingsAction_);
        clear(ic);
    }

    void reset(const InputMethodEntry &, InputContextEvent &event) override {
        clear(event.inputContext());
    }

    void keyEvent(const InputMethodEntry &entry, KeyEvent &event) override {
        auto *ic = event.inputContext();
        if (sensitive(ic)) {
            voice_.cancel(ic);
            return;
        }
        const auto session = ensureSession(ic, entry.uniqueName() == "nova");
        if (!session) {
            return;
        }

        if (voiceEnabled_) {
            const auto *pending = api_.get_input(session);
            if (voice_.keyEvent(event, voiceCtrl_, !pending || !*pending)) {
                return;
            }
        }
        auto states = event.rawKey().states() &
                      KeyStates{KeyState::Mod1, KeyState::CapsLock, KeyState::Shift,
                                KeyState::Ctrl, KeyState::Super};
        if (phraseKey(ic, session, event, states)) {
            return;
        }
        if (states.test(KeyState::Super)) {
            states |= KeyState::Super2;
        }
        auto mask = static_cast<std::uint32_t>(states);
        if (event.isRelease()) {
            mask |= rimeReleaseMask;
        }

        if (!event.isRelease() && !api_.get_option(session, "ascii_mode") &&
            event.rawKey().sym() >= FcitxKey_a && event.rawKey().sym() <= FcitxKey_z &&
            !states.testAny(KeyStates{KeyState::Ctrl, KeyState::Mod1, KeyState::Super})) {
            const auto *input = api_.get_input(session);
            if (!input || !*input) {
                syncSurrounding(api_, session, ic);
            }
        }
        const bool wasAscii = api_.get_option(session, "ascii_mode");
        if (api_.process_key(session, event.rawKey().sym(), mask)) {
            event.filterAndAccept();
        }
        if (wasAscii != api_.get_option(session, "ascii_mode")) {
            ic->updateUserInterface(UserInterfaceComponent::StatusArea);
        }
        consumeCommit(ic, session);
        update(ic, session);
    }

    std::string subMode(const InputMethodEntry &, InputContext &ic) override {
        const auto session = state(&ic).session;
        if (!session) {
            return {};
        }
        return api_.get_option(session, "ascii_mode") ? "英" : "中";
    }

    std::shared_ptr<const NovaUIContent> content(InputContext *ic) {
        return state(ic).content;
    }

    bool modelReady(InputContext *ic) {
        const auto session = state(ic).session;
        char ready[4]{};
        return session && api_.get_property(session, "nova_lm_ready", ready, sizeof(ready)) &&
               ready[0] == '1' && ready[1] == '\0';
    }

    void panelAction(InputContext *ic, NovaUIActionKind kind, int value) {
        const auto session = state(ic).session;
        if (!session || !ic->hasFocus() || sensitive(ic)) {
            return;
        }
        switch (kind) {
        case NOVA_ACTION_SELECT:
            nova_ui_rime_select_candidate(&api_, session, value);
            break;
        case NOVA_ACTION_PIN:
            // The shared bridge emulates a digit. A pointer click must select
            // the visible alternative even when typed digits stay in the box.
            if (inputBox_) {
                api_.set_property(session, "nova_input_box", "0");
            }
            nova_ui_rime_pin_alternative(&api_, session, value);
            if (inputBox_) {
                api_.set_property(session, "nova_input_box", "1");
            }
            break;
        case NOVA_ACTION_FOCUS:
        case NOVA_ACTION_CURSOR:
            nova_ui_rime_move_cursor(&api_, session, value);
            break;
        case NOVA_ACTION_LETTER:
            nova_ui_rime_move_letter_cursor(&api_, session, value);
            break;
        }
        consumeCommit(ic, session);
        update(ic, session);
    }

    void page(InputContext *ic, bool up) {
        const auto session = state(ic).session;
        if (session && ic->hasFocus() && !sensitive(ic) &&
            nova_ui_rime_turn_page(&api_, session, up)) {
            consumeCommit(ic, session);
            update(ic, session);
        }
    }

    std::string themePath() { return setting("theme_path", ""); }

    FCITX_ADDON_EXPORT_FUNCTION(Nova, themePath);
    FCITX_ADDON_EXPORT_FUNCTION(Nova, content);
    FCITX_ADDON_EXPORT_FUNCTION(Nova, panelAction);
    FCITX_ADDON_EXPORT_FUNCTION(Nova, page);
    FCITX_ADDON_EXPORT_FUNCTION(Nova, modelReady);

private:
    static bool sensitive(InputContext *ic) {
        return ic->capabilityFlags().testAny(CapabilityFlag::PasswordOrSensitive);
    }

    State &state(InputContext *ic) { return *ic->propertyFor(&stateFactory_); }

    static std::filesystem::path auxBuild(const YAML::Node &settings) {
        if (!settings.IsMap()) {
            return {};
        }
        const auto path = std::filesystem::path(settings["aux_build"].as<std::string>(""));
        std::error_code error;
        if (path.parent_path() == userData() / "aux-builds" &&
            std::filesystem::is_regular_file(path / "nova_wx.table.bin", error)) {
            return path;
        }
        return {};
    }

    static std::filesystem::path initialAuxBuild() {
        try {
            return auxBuild(YAML::LoadFile((userData() / "settings.json").string()));
        } catch (const YAML::Exception &) {
            return {};
        }
    }

    void refreshSettings() {
        const auto path = userData() / "settings.json";
        std::error_code error;
        const auto modified = std::filesystem::last_write_time(path, error);
        if (settingsLoaded_ && modified == settingsTime_) {
            return;
        }
        settingsTime_ = modified;
        settingsLoaded_ = true;
        voiceEnabled_ = false;
        try {
            if (error == std::errc::no_such_file_or_directory) {
                settings_.reset();
            } else if (!error) {
                const auto config = YAML::LoadFile(path.string());
                if (config.IsMap()) {
                    settings_.reset(config);
                }
            }
            voiceEnabled_ = !error && setting("voice_enabled", "") == "true" && !setting("voice_dir", "").empty();
            voiceCtrl_ = setting("voice_hotkey", "") == "right_ctrl";
            fonts_.refresh(setting("font_set", ""));
            inputBox_ = false;
            if (const auto path = themePath(); !path.empty()) {
                std::unique_ptr<NovaUITheme, decltype(&nova_ui_theme_free)> theme(
                    nova_ui_theme_load(path.c_str()), nova_ui_theme_free);
                inputBox_ = theme && std::string_view(nova_ui_theme_get(theme.get(), "layout/mode")) == "input_box";
            }
            // 2.0 reads the selected codes.tsv directly. Only the classic
            // decoder needs librime's process-wide prebuilt directory changed.
            phonoshape_ = setting("engine", settings_.IsMap() ? "engine-classic" : "engine-phonoshape")
                          == "engine-phonoshape";
            if (!phonoshape_) {
                const auto next = auxBuild(settings_);
                if (next != auxBuild_) {
                    instance_->inputContextManager().foreach([this](InputContext *ic) {
                        auto &current = state(ic);
                        if (current.session) {
                            clear(ic);
                            current.session = 0;
                            current.layout.clear();
                            current.settingsRevision = 0;
                        }
                        return true;
                    });
                    runtime_.restart(next);
                    auxBuild_ = next;
                }
            }
            ++settingsRevision_;
        } catch (const YAML::Exception &exception) {
            FCITX_WARN() << "Nova settings: " << exception.what();
        }
    }

    std::string setting(const char *name, const char *fallback) const {
        if (!settings_.IsMap()) {
            return fallback;
        }
        return settings_[name].as<std::string>(fallback);
    }

    std::string property(const char *name) const {
        const auto props = settings_.IsMap() ? settings_["properties"] : YAML::Node{};
        return props && props.IsMap() ? props[name].as<std::string>("") : "";
    }

    std::optional<bool> options(const char *name) const {
        const auto opts = settings_.IsMap() ? settings_["options"] : YAML::Node{};
        if (opts && opts.IsMap()) {
            const auto value = opts[name];
            if (value && value.IsScalar()) {
                try {
                    return value.as<bool>();
                } catch (const YAML::Exception &) {
                }
            }
        }
        return std::nullopt;
    }

    RimeSessionId ensureSession(InputContext *ic, bool quanpin) {
        if (api_.is_maintenance_mode()) {
            return 0;
        }

        refreshSettings();
        auto &current = state(ic);
        if (!current.session) {
            const auto session = api_.create_session();
            if (!session) {
                return 0;
            }
            if (!api_.select_schema(session, "nova")) {
                api_.destroy_session(session);
                FCITX_WARN() << "Nova 方案尚未部署";
                return 0;
            }
            current.session = session;
        }
        const auto session = current.session;
        const auto layout = quanpin ? setting("layout", "quanpin") : "zrm";
        if (current.settingsRevision != settingsRevision_ || current.layout != layout) {
            if (!current.layout.empty()) {
                clear(ic);
            }
            api_.set_option(session, "flypy", False);
            api_.set_option(session, "mspy", False);
            api_.set_option(session, "sogou", False);
            const auto type = quanpin ? property("nova_layout_type") : std::string{};
            const bool ps = phonoshape_ && type != "table";
            const bool overrideZrm = quanpin && layout == "zrm" && !property("nova_layout_override").empty();
            const auto dir = quanpin ? property("nova_layout_dir") : std::string{};
            api_.set_option(session, "zrm", !ps && layout == "zrm" && !overrideZrm);
            api_.set_property(session, "nova_layout_override", !ps && overrideZrm ? "1" : "");
            api_.set_option(session, "quanpin", !ps && layout == "quanpin");
            api_.set_property(session, "nova_layout", layout.c_str());
            api_.set_property(session, "nova_layout_type", ps ? "phonoshape" : type.c_str());
            api_.set_property(session, "nova_layout_dir", ps ? "" : dir.c_str());
            const bool lower = layout != "quanpin" && setting("ps_aux_mode", "explicit") == "lower";
            api_.set_property(session, "nova_ps_sp", ps ? layout.c_str() : "");
            api_.set_property(session, "nova_ps_sp_dir", ps ? dir.c_str() : "");
            api_.set_property(session, "nova_ps_aux", ps ? setting("aux", "aux-zrm").c_str() : "");
            api_.set_property(session, "nova_ps_aux_dir", ps ? property("nova_ps_aux_dir").c_str() : "");
            api_.set_property(session, "nova_ps_aux_mode", ps ? (lower ? "lower" : "explicit") : "");
            api_.set_property(session, "nova_ps_lead", ps && !lower ? setting("ps_lead", "").c_str() : "");
            api_.set_property(session, "nova_input_box", inputBox_ ? "1" : "0");
            api_.set_property(session, "nova_candidate_count", setting("candidate_count", "8").c_str());
            // An empty model property makes nova-lm fall back to the bundled Nova-1.
            for (const auto *name : {"nova_dicts", "nova_keymap_dirs", "nova_phrases_dirs",
                                     "nova_algebra_dirs", "nova_punct_dirs", "nova_hooks",
                                     "nova_fuzzy", "nova_phrases_mode", "nova_aux_scheme",
                                     "nova_lm_model", "nova_lm_tau", "nova_lm_repick_tau",
                                     "nova_lm_reranker", "nova_lm_reranker_weight"}) {
                api_.set_property(session, name, property(name).c_str());
            }
            api_.set_property(session, "nova_user_lua_dir", userData().c_str());
            api_.set_property(session, "nova_missing_blocks", fonts_.missingBlocks().c_str());
            api_.set_property(session, "nova_lm_app", ic->program().c_str());
            api_.set_property(session, "nova_learn_off", privateApp(ic->program()) ? "1" : "");
            api_.set_property(session, "nova_plugins_gen", std::to_string(settingsRevision_).c_str());
            api_.set_property(session, "nova_overview_mode", "auto");
            api_.set_property(session, "nova_lm_inference", setting("inference_backend", "cpu").c_str());
            api_.set_property(session, "nova_lm_input_style", setting("input_style", "").c_str());
            api_.set_property(session, "nova_lm_auto_fix", setting("auto_fix_chars", "").c_str());
            if (current.settingsRevision != settingsRevision_) {
                for (const auto *name : {"full_shape", "ascii_punct", "english", "jianpin", "typo_correct"}) {
                    api_.set_option(session, name, options(name).value_or(false));
                }
            }
            current.layout = layout;
            current.settingsRevision = settingsRevision_;
        }
        return session;
    }

    void consumeCommit(InputContext *ic, RimeSessionId session) {
        RIME_STRUCT(RimeCommit, commit);
        if (api_.get_commit(session, &commit)) {
            if (commit.text) {
                ic->commitString(commit.text);
            }
            api_.free_commit(&commit);
            instance_->resetCompose(ic);
        }
    }

    bool allowVoice(InputContext *ic) {
        if (!voiceEnabled_ || !ic->hasFocus() || sensitive(ic) || privateApp(ic->program())) {
            return false;
        }
        const auto method = instance_->inputMethod(ic);
        std::error_code error;
        const auto modified = std::filesystem::last_write_time(userData() / "settings.json", error);
        return (method == "nova" || method == "nova-zrm") && !error && modified == settingsTime_;
    }

    // Show the prompt in the candidate window. Opening another application here
    // would move focus away from the client before the new phrase is committed.
    bool phraseKey(InputContext *ic, RimeSessionId session, KeyEvent &event, KeyStates states) {
        auto &current = state(ic);
        auto &draft = current.phrase;
        const auto key = event.rawKey();
        const auto sym = key.sym();
        if (draft.text.empty()) {
            if (event.isRelease() || (sym != FcitxKey_p && sym != FcitxKey_P) ||
                !states.test(KeyState::Ctrl) || privateApp(ic->program())) {
                return false;
            }
            const auto shortcut = setting("phrase_hotkey", "ctrl_shift_p");
            states &= KeyStates{KeyState::Ctrl, KeyState::Mod1, KeyState::Shift, KeyState::Super};
            if (!((shortcut == "ctrl_alt_p" && states == KeyStates{KeyState::Ctrl, KeyState::Mod1}) ||
                  (shortcut == "ctrl_shift_p" && states == KeyStates{KeyState::Ctrl, KeyState::Shift}))) {
                return false;
            }
            const auto *input = api_.get_input(session);
            RIME_STRUCT(RimeContext, context);
            if (!input || !*input || !api_.get_context(session, &context)) {
                return true; // leave this shortcut unfiltered for the client
            }
            if (context.menu.num_candidates && context.menu.candidates[0].text) {
                draft.text = context.menu.candidates[0].text;
            }
            api_.free_context(&context);
            if (draft.text.empty()) {
                return true;
            }
            if (current.idleTimer) {
                current.idleTimer->setEnabled(false);
            }
        } else if (key.isModifier()) {
            return true; // let the client see the matching modifier releases
        } else if (event.isRelease()) {
            event.filterAndAccept();
            return true;
        } else if (sym == FcitxKey_Escape ||
                   states.testAny(KeyStates{KeyState::Ctrl, KeyState::Mod1, KeyState::Super})) {
            draft = {};
            update(ic, session);
            if (sym == FcitxKey_Escape) {
                event.filterAndAccept();
            }
            return true;
        } else if (sym == FcitxKey_BackSpace && !draft.code.empty()) {
            draft.code.pop_back();
        } else if (sym >= FcitxKey_a && sym <= FcitxKey_z && draft.code.size() < 64) {
            draft.code += static_cast<char>(sym);
        } else if ((sym == FcitxKey_Return || sym == FcitxKey_KP_Enter) && !draft.code.empty()) {
            event.filterAndAccept();
            if (!draft.save(userData())) {
                showStatus(ic, "短语未保存，请重试或按 Esc 取消");
                return true;
            }
            const auto text = outputText(api_, session, draft.text.c_str());
            draft = {};
            api_.set_property(session, "nova_phrases_reload", "1");
            api_.clear_composition(session);
            ic->commitString(text);
            instance_->resetCompose(ic);
            update(ic, session);
            return true;
        }
        event.filterAndAccept();
        showStatus(ic, "添加短语「" + draft.text + "」  编码 " + draft.code + "▏  回车保存 · Esc 取消");
        return true;
    }

    void showStatus(InputContext *ic, const std::string &text) {
        struct Status {
            std::string text;
            NovaUIContent content{};
        };
        auto status = std::make_shared<Status>();
        status->text = text;
        status->content.preedit = status->text.c_str();
        status->content.sel_location = -1;
        state(ic).content = std::shared_ptr<const NovaUIContent>(status, &status->content);
        ic->inputPanel().reset();
        ic->inputPanel().setAuxUp(Text(text));
        ic->updateUserInterface(UserInterfaceComponent::InputPanel);
    }

    void voiceResult(InputContext *ic, const std::string &text, bool complete) {
        if (!complete) {
            showStatus(ic, text);
            return;
        }
        auto &current = state(ic);
        ic->inputPanel().reset();
        current.content.reset();
        if (!text.empty() && current.session && allowVoice(ic)) {
            ic->commitString(outputText(api_, current.session, text.c_str()));
            instance_->resetCompose(ic);
        }
        ic->updateUserInterface(UserInterfaceComponent::InputPanel);
    }

    void clear(InputContext *ic) {
        voice_.cancel(ic);
        auto &current = state(ic);
        current.phrase = {};
        if (current.idleTimer) {
            current.idleTimer->setEnabled(false);
        }
        if (!current.session) {
            return;
        }
        // Rime clears pending modifier taps on a non-modifier event. A focus
        // change can split the two halves of Shift, so cancel the tap here.
        api_.process_key(current.session, FcitxKey_VoidSymbol, rimeReleaseMask);
        api_.clear_composition(current.session);
        api_.set_property(current.session, "nova_lm_reset", "1");
        current.content.reset();
        ic->inputPanel().reset();
        instance_->resetCompose(ic);
        ic->updatePreedit();
        ic->updateUserInterface(UserInterfaceComponent::InputPanel);
    }

    void notifyMissingGlyph(const RimeContext &context) {
        if (fontNoticeDone_) {
            return;
        }
        bool missing = fonts_.missing(context.commit_text_preview);
        for (int i = 0; !missing && i < context.menu.num_candidates; ++i) {
            missing = fonts_.missing(context.menu.candidates[i].text);
        }
        if (!missing) {
            return;
        }
        fontNoticeDone_ = true;
        const auto marker = userData() / ".missing-font-notified";
        std::error_code error;
        if (std::filesystem::exists(marker, error)) {
            return;
        }
        if (auto *module = instance_->addonManager().addon("notifications", true)) {
            const auto settings = (userData().parent_path() / "nova-tools/nova-settings").string();
            const auto id = module->call<INotifications::sendNotification>(
                "Nova", 0, "fcitx-nova", "Nova 星语 · 部分生僻字无法显示",
                "可在插件市场安装遍黑体等 CJK 扩展字体。", std::vector<std::string>{"fonts", "查看字体"},
                10000, [settings](const std::string &action) {
                    if (action == "fonts") {
                        startProcess({settings, "--fonts"});
                    }
                }, NotificationClosedCallback{});
            if (id) {
                const auto fd = open(marker.c_str(), O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
                if (fd >= 0) {
                    close(fd);
                }
            }
        }
    }

    void update(InputContext *ic, RimeSessionId session) {
        auto &panel = ic->inputPanel();
        auto &current = state(ic);
        panel.reset();
        current.content.reset();
        RIME_STRUCT(RimeContext, context);
        if (api_.get_context(session, &context)) {
            current.content = makeContent(api_, session, context);
            if (!sensitive(ic)) {
                notifyMissingGlyph(context);
            }
            if (context.composition.length && context.composition.preedit) {
                const auto &composition = context.composition;
                const auto raw = outputText(api_, session, composition.preedit);
                panel.setPreedit(Text(raw));
                if (ic->capabilityFlags().test(CapabilityFlag::Preedit)) {
                    const char *preview = options("inline_candidate").value_or(true)
                                              ? context.commit_text_preview : nullptr;
                    auto display = preview && *preview ? outputText(api_, session, preview) : raw;
                    if (preview && *preview && utf8::length(display) != utf8::length(std::string_view(preview))) {
                        display = preview;
                    }
                    Text client(display, TextFormatFlag::Underline);
                    // Keep the popup anchored at the start of the composition.
                    client.setCursor(0);
                    panel.setClientPreedit(client);
                }
            }
            if (context.menu.num_candidates > 0) {
                panel.setCandidateList(std::make_unique<CandidatePage>(*this, ic, context, api_, session));
            }
            api_.free_context(&context);
        }
        ic->updatePreedit();
        ic->updateUserInterface(UserInterfaceComponent::InputPanel);
        scheduleIdle(ic, session);
    }

    void scheduleIdle(InputContext *ic, RimeSessionId session) {
        auto &timer = state(ic).idleTimer;
        const char *input = api_.get_input(session);
        char raw[16]{};
        int ms = 0;
        if (input && *input && !api_.get_option(session, "ascii_mode") &&
            api_.get_property(session, "nova_idle_ms", raw, sizeof(raw)) && raw[sizeof(raw) - 1] == '\0') {
            const auto delay = std::string_view(raw);
            const auto end = delay.data() + delay.size();
            const auto result = std::from_chars(delay.data(), end, ms);
            if (result.ec != std::errc{} || result.ptr != end) {
                ms = 0;
            }
        }
        if (ms <= 0) {
            if (timer) {
                timer->setEnabled(false);
            }
            return;
        }

        const auto deadline = now(CLOCK_MONOTONIC) + std::clamp(ms, 50, 10000) * 1000;
        if (!timer) {
            timer = instance_->eventLoop().addTimeEvent(CLOCK_MONOTONIC, deadline, 0,
                                                         [this, ic](EventSourceTime *, uint64_t) {
                const auto method = instance_->inputMethod(ic);
                if (!ic->hasFocus() || sensitive(ic) || (method != "nova" && method != "nova-zrm")) {
                    return true;
                }
                const auto session = ensureSession(ic, method == "nova");
                const char *input = session ? api_.get_input(session) : nullptr;
                if (input && *input) {
                    api_.set_property(session, "nova_idle_fired", "1");
                    api_.process_key(session, FcitxKey_F20, 0);
                    consumeCommit(ic, session);
                    update(ic, session);
                }
                return true;
            });
        } else {
            timer->setTime(deadline);
        }
        timer->setOneShot();
    }

    Instance *instance_;
    SimpleAction settingsAction_;
    YAML::Node settings_;
    FontSupport fonts_;
    bool fontNoticeDone_ = false;
    bool settingsLoaded_ = false;
    bool phonoshape_ = false;
    bool inputBox_ = false;
    bool voiceEnabled_ = false;
    bool voiceCtrl_ = false;
    std::filesystem::file_time_type settingsTime_ = std::filesystem::file_time_type::min();
    std::size_t settingsRevision_ = 1;
    std::filesystem::path auxBuild_;
    RimeRuntime runtime_;
    RimeApi &api_;
    FactoryFor<State> stateFactory_;
    Voice voice_;
    std::unique_ptr<HandlerTableEntry<EventHandler>> focusOut_, capability_;
};

void Candidate::select(InputContext *ic) const {
    engine_.panelAction(ic, NOVA_ACTION_SELECT, index_);
}

void CandidatePage::prev() { engine_.page(ic_, true); }
void CandidatePage::next() { engine_.page(ic_, false); }

class NovaFactory final : public AddonFactory {
public:
    AddonInstance *create(AddonManager *manager) override {
        return new Nova(manager->instance());
    }
};

} // namespace
} // namespace nova

FCITX_ADDON_FACTORY_V2(nova, nova::NovaFactory)
