#include "panel-interface.h"

#include <algorithm>
#include <chrono>
#include <iostream>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <string_view>
#include <thread>
#include <vector>
#include <fcitx-utils/eventdispatcher.h>
#include <fcitx/addonmanager.h>
#include <fcitx/event.h>
#include <fcitx/focusgroup.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputmethodengine.h>
#include <fcitx/inputmethodgroup.h>
#include <fcitx/inputmethodmanager.h>
#include <fcitx/instance.h>

using namespace fcitx;

namespace {

class TestContext : public InputContext {
public:
    TestContext(InputContextManager &manager, FocusGroup &group, const char *name)
        : InputContext(manager, name) {
        setFocusGroup(&group);
        setCapabilityFlags(CapabilityFlag::Preedit);
        created();
    }
    ~TestContext() override { destroy(); }
    const char *frontend() const override { return "nova-smoke"; }

    bool press(Key key, bool release = false) {
        KeyEvent event(this, key, release);
        return keyEvent(event);
    }

    void type(std::string_view letters) {
        for (unsigned char key : letters) {
            const Key symbol(static_cast<KeySym>(key));
            press(symbol);
            press(symbol, true);
        }
    }

    std::vector<std::string> commits;

private:
    void commitStringImpl(const std::string &text) override { commits.push_back(text); }
    void deleteSurroundingTextImpl(int, unsigned int) override {}
    void forwardKeyImpl(const ForwardKeyEvent &) override {}
    void updatePreeditImpl() override {}
};

void require(bool condition, const char *message) {
    if (!condition) {
        throw std::runtime_error(message);
    }
}

void run(Instance &instance) {
    auto *engine = instance.addonManager().addon("nova", true);
    require(engine, "Fcitx could not load the Nova add-on");

    auto group = instance.inputMethodManager().currentGroup();
    group.inputMethodList() = {InputMethodGroupItem("keyboard-us"),
                               InputMethodGroupItem("nova"),
                               InputMethodGroupItem("nova-zrm")};
    group.setDefaultInputMethod("nova");
    instance.inputMethodManager().setGroup(std::move(group));
    FocusGroup focus("nova-smoke", instance.inputContextManager());
    TestContext first(instance.inputContextManager(), focus, "first-app");
    TestContext second(instance.inputContextManager(), focus, "second-app");
    first.focusIn();
    instance.setCurrentInputMethod(&first, "nova", true);
    require(instance.inputMethod(&first) == "nova", "The full-pinyin entry is unavailable");

    for (int attempt = 0; attempt < 25; ++attempt) {
        first.type("nihao");
        if (engine->call<INova::modelReady>(&first)) {
            break;
        }
        first.press(Key(FcitxKey_Escape));
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    require(engine->call<INova::modelReady>(&first), "Nova did not load the official model");
    first.press(Key(FcitxKey_Escape));
    first.type("nihao");
    first.press(Key(FcitxKey_space));
    if (first.commits != std::vector<std::string>{"你好"}) {
        for (const auto &commit : first.commits) {
            std::cerr << "Commit received: " << commit << '\n';
        }
    }
    require(first.commits == std::vector<std::string>{"你好"}, "Full-pinyin commit failed");

    const auto mode = [&] {
        return instance.inputMethodEngine(&first)->subMode(*instance.inputMethodEntry(&first), first);
    };
    first.press(Key(FcitxKey_Shift_L, KeyState::Shift));
    first.press(Key(FcitxKey_Shift_L, KeyState::Shift), true);
    require(mode() == "英" && !first.press(Key(FcitxKey_a)),
            "Shift did not switch to English passthrough");
    first.press(Key(FcitxKey_Shift_L, KeyState::Shift));
    first.press(Key(FcitxKey_Shift_L, KeyState::Shift), true);

    require(mode() == "中", "A deliberate Shift tap did not restore Chinese input");

    first.press(Key(FcitxKey_Shift_L, KeyState::Shift));
    first.focusOut();
    first.focusIn();
    first.press(Key(FcitxKey_Shift_L, KeyState::Shift), true);
    require(mode() == "中", "A Shift release after losing focus switched Nova into English");

    instance.setCurrentInputMethod(&first, "nova-zrm", true);
    require(instance.inputMethod(&first) == "nova-zrm", "The Ziranma entry is unavailable");
    first.type("nihk");
    first.press(Key(FcitxKey_space));
    require(first.commits.back() == "你好" && first.commits.size() == 2, "Ziranma commit failed");

    instance.setCurrentInputMethod(&first, "nova", true);
    first.type("woxihuanhecha");
    auto tree = engine->call<INova::content>(&first);
    require(tree && tree->block_count > 1, "The panel received no sentence blocks");
    first.press(Key(FcitxKey_Tab));
    tree = engine->call<INova::content>(&first);
    require(static_cast<bool>(tree), "Tab unexpectedly dismissed the composition");
    auto *end = tree->blocks + tree->block_count;
    auto *block = std::find_if(tree->blocks, end, [](const NovaUIBlock &value) {
        return value.focused && value.alt_count > 0;
    });
    require(block != end, "Tab did not focus a block with alternatives");

    const std::string replacement = block->alts[0].text;
    const auto from = block->from;
    const auto to = block->to;
    engine->call<INova::panelAction>(&first, NOVA_ACTION_PIN, 1);
    tree = engine->call<INova::content>(&first);
    require(static_cast<bool>(tree), "Clicking an alternative dismissed the composition");
    // 2.0 can re-segment a chosen phrase into several adjacent pinned words.
    // Require the exact same covered span and every character of the choice.
    std::string pinned;
    auto next = from;
    for (int i = 0; i < tree->block_count && next < to; ++i) {
        const auto &part = tree->blocks[i];
        if (part.pinned && part.from == next) {
            pinned += part.word.text;
            next = part.to;
        }
    }
    require(next == to && pinned == replacement && first.commits.size() == 2,
            "Clicking an alternative did not pin the replacement");

    second.focusIn();
    require(!engine->call<INova::content>(&first), "Switching apps left a stale panel");
    instance.setCurrentInputMethod(&second, "nova", true);
    second.type("nihao");
    second.press(Key(FcitxKey_space));
    require(second.commits == std::vector<std::string>{"你好"},
            "Composition leaked across input contexts");

    block = nullptr;
    for (const auto *typing : {"shurudeshihoushouxuanziwufayonganshuziyijinxingxuanze",
                               "wodexihuanhecha", "woxihuanhech", "woxhuanhecha",
                               "jintiantianqihhao", "woxiangchihaochide", "xiex"}) {
        second.press(Key(FcitxKey_Escape));
        second.type(typing);
        tree = engine->call<INova::content>(&second);
        if (!tree || tree->block_count < 2) {
            continue;
        }
        end = tree->blocks + tree->block_count;
        const auto *alternative = std::find_if(tree->blocks, end, [](const NovaUIBlock &value) {
            return value.overview && value.alt_count > 0;
        });
        if (alternative != end) {
            block = alternative;
            break;
        }
    }
    require(block, "The overview regression inputs did not produce an alternative");
    const std::string overviewReplacement = block->alts[0].text;
    const auto overviewFrom = block->from;
    second.press(Key(FcitxKey_1));
    tree = engine->call<INova::content>(&second);
    require(tree && second.commits.size() == 1 &&
                std::any_of(tree->blocks, tree->blocks + tree->block_count,
                            [&](const NovaUIBlock &value) {
                                return value.pinned && value.from == overviewFrom &&
                                       value.word.text == overviewReplacement;
                            }),
            "Key 1 did not pin the first overview alternative");
    second.press(Key(FcitxKey_Escape));

    // Change the default layout without replacing the existing Fcitx input method.
    const auto data = std::filesystem::path(std::getenv("FCITX_DATA_HOME"));
    const auto layout = data / "nova-data/plugins/flypy";
    const auto settings = data / "nova/settings.json";
    {
        std::ofstream config(settings);
        config << "layout: flypy\noptions: {english: true}\nproperties:\n  nova_layout_type: shuangpin\n"
               << "  nova_layout_dir: " << layout.string() << "/\n";
    }
    second.type("nihc");
    second.press(Key(FcitxKey_space));
    require(second.commits == std::vector<std::string>{"你好", "你好"},
            "Live switch to Xiaohe double pinyin failed");
    second.type("woysgithub");
    require(second.inputPanel().clientPreedit().toString() == "我用github",
            "Mixed English at the end of a Xiaohe sentence failed");
    second.press(Key(FcitxKey_Escape));
    std::filesystem::remove(settings);
    second.type("nihao");
    second.press(Key(FcitxKey_space));
    require(second.commits.size() == 3 && second.commits.back() == "你好",
            "Live switch back to full pinyin failed");

    const auto override = data / "nova/test-zrm";
    std::filesystem::create_directories(override);
    std::ofstream(override / "keys.tsv") << "ni\tni\nhc\thao\n";
    {
        std::ofstream config(settings);
        config << "layout: zrm\nproperties:\n  nova_layout_type: shuangpin\n"
               << "  nova_layout_override: 1\n  nova_layout_dir: " << override.string() << "/\n";
    }
    second.type("nihc");
    second.press(Key(FcitxKey_space));
    require(second.commits.size() == 4 && second.commits.back() == "你好",
            "Nova ignored the imported natural-code table");
    std::filesystem::remove(settings);

    if (const auto *market = std::getenv("NOVA_TEST_MARKET")) {
        const auto path = std::filesystem::path(market);
        {
            std::ofstream config(settings);
            config << "layout: wubi86\nproperties:\n  nova_layout_type: table\n"
                   << "  nova_layout_dir: " << (path / "wubi86").string() << "/\n";
        }
        second.type("wqiy");
        second.press(Key(FcitxKey_space));
        require(second.commits.size() == 5 && second.commits.back() == "你",
                "Market Wubi shape-code plugin failed");
        std::filesystem::remove(settings);

        {
            std::ofstream config(settings);
            config << "layout: quanpin\nproperties:\n  nova_punct_dirs: |\n";
            for (const auto *id : {"symbols", "datetime", "emoji"}) {
                config << "    " << (path / id).string() << "/\n";
            }
        }
        second.type("orq");
        auto *candidates = second.inputPanel().candidateList().get();
        require(candidates && candidates->size() > 0 &&
                    candidates->candidate(0).text().toString().size() == 10,
                "The date plugin was unavailable through the Linux frontend");
        second.press(Key(FcitxKey_Escape));
        std::filesystem::create_directories(data / "nova/plugin_settings");
        std::ofstream(data / "nova/plugin_settings/symbols.tsv") << "lead\tslash\n";
        std::filesystem::last_write_time(settings, std::filesystem::file_time_type::clock::now());
        second.type("/fh");
        candidates = second.inputPanel().candidateList().get();
        require(candidates && candidates->size() > 0 && candidates->candidate(0).text().toString() == "©",
                "The slash-prefixed symbol plugin was unavailable through the Linux frontend");
        second.press(Key(FcitxKey_Escape));
        {
            const auto punct = path / "pending-punctuation";
            std::ofstream config(settings);
            config << "layout: quanpin\nproperties:\n  nova_keymap_dirs: " << punct.string() << "/\n";
        }
        second.commits.clear();
        second.type("nihao,");
        require(second.commits.empty() && second.inputPanel().clientPreedit().toString() == "你好，",
                "The punctuation plugin lost its queued prefix");
        second.type("nihao");
        second.press(Key(FcitxKey_space));
        require(second.commits == std::vector<std::string>{"你好，你好"},
                "The punctuation plugin did not commit the prefix with the current clause");
        std::filesystem::remove(settings);
        std::filesystem::remove(data / "nova/plugin_settings/symbols.tsv");

        const auto keymap = data / "nova/one";
        std::filesystem::create_directories(keymap);
        std::ofstream(keymap / "keys.yaml") << "number_one_commits: true\n";
        {
            std::ofstream config(settings);
            config << "layout: quanpin\nproperties:\n  nova_keymap_dirs: " << keymap.string()
                   << "/\n  nova_hooks: " << (path / "mode-switch").string() << "/\n";
        }
        second.type("nihao");
        tree = engine->call<INova::content>(&second);
        require(tree && tree->alt_label_start == 2, "The keymap did not move alternative labels to 2");
        second.press(Key(FcitxKey_1));
        require(second.commits.size() == 2 && second.commits.back() == "你好",
                "number_one_commits did not accept the first candidate");
        std::filesystem::create_directories(data / "nova/plugin_data");
        second.press(Key(FcitxKey_F, KeyStates{KeyState::Ctrl, KeyState::Shift}));
        second.type("ruanjian");
        require(second.inputPanel().clientPreedit().toString() == "軟件",
                "Traditional output was not reflected in the inline preview");
        candidates = second.inputPanel().candidateList().get();
        require(candidates && candidates->candidate(0).text().toString() == "軟件",
                "Traditional output was not reflected in the standard panel");
        second.press(Key(FcitxKey_space));
        require(second.commits.back() == "軟件", "Traditional output was not committed");
        {
            std::ofstream config(settings);
            config << "layout: quanpin\noptions: {english: true}\nproperties:\n  nova_aux_scheme: zrm\n  nova_hooks: |\n";
            for (const auto *id : {"component-lookup", "english-complete", "aux-code-hint"}) {
                config << "    " << (path / id).string() << "/\n";
            }
        }
        second.type("ruanjian");
        require(second.inputPanel().clientPreedit().toString() == "软件",
                "Unloading mode-switch left traditional output active");
        second.press(Key(FcitxKey_Escape));
        auto hasAlternative = [&](std::string_view word) {
            const auto content = engine->call<INova::content>(&second);
            if (!content) {
                return false;
            }
            for (int i = 0; i < content->block_count; ++i) {
                const auto &item = content->blocks[i];
                for (int j = 0; j < item.alt_count; ++j) {
                    if (item.alts[j].text == word) {
                        return true;
                    }
                }
            }
            return false;
        };
        second.type("huohuohuohuo");
        require(hasAlternative("燚"), "Component lookup did not add 燚");
        second.press(Key(FcitxKey_Escape));
        second.type("pyth");
        require(hasAlternative("python"), "English prefix completion did not add python");
        second.press(Key(FcitxKey_Escape));
        second.type("ni");
        second.press(Key(FcitxKey_Tab));
        tree = engine->call<INova::content>(&second);
        require(tree && tree->annotations && *tree->annotations, "Missing auxiliary code annotation");
        second.press(Key(FcitxKey_Escape));
        std::filesystem::remove(settings);
        std::cout << "Market Wubi, date, slash-prefixed symbol and pending punctuation checks passed.\n";
    }

    const Key phraseKey(FcitxKey_P, KeyStates{KeyState::Ctrl, KeyState::Shift});
    const auto phrases = data / "nova/nova_phrases.txt";
    const auto before = second.commits.size();
    require(!second.press(phraseKey), "Phrase shortcut intercepted a client shortcut without a preedit");
    second.type("nihao");
    require(second.press(phraseKey), "Phrase shortcut did not capture the top candidate");
    second.type("test");
    second.press(Key(FcitxKey_Escape));
    require(!std::filesystem::exists(phrases) && second.commits.size() == before &&
                second.inputPanel().clientPreedit().toString() == "你好",
            "Cancelling a phrase changed the input or created data");
    second.press(phraseKey);
    second.type("zzqx");
    second.press(Key(FcitxKey_BackSpace));
    second.press(Key(FcitxKey_Return));
    require(second.commits.size() == before + 1 && second.commits.back() == "你好",
            "Saving a phrase did not commit the original candidate exactly once");
    std::string saved;
    std::ifstream file(phrases);
    require(std::getline(file, saved) && saved == "你好\tzzq", "Wrong phrase or code on disk");
    second.type("zzq");
    require(second.inputPanel().clientPreedit().toString() == "你好", "New phrase was not reloaded immediately");
    second.press(phraseKey);
    second.type("zzq");
    second.press(Key(FcitxKey_Return));
    std::ifstream reread(phrases);
    require(std::getline(reread, saved) && !std::getline(reread, saved), "Duplicate phrase was appended");
    second.type("nihao");
    second.press(phraseKey);
    second.type("private");
    second.focusOut();
    second.focusIn();
    require(second.inputPanel().auxUp().empty() && second.inputPanel().clientPreedit().empty(),
            "Focus change did not cancel quick phrase mode");
    std::cout << "Quick phrase capture, cancellation, deduplication and immediate reload passed.\n";

    for (const int count : {3, 9}) {
        const auto theme = data / "nova-data/nova_themes/inputbox-light.yaml";
        std::ofstream(settings) << "engine: engine-" << (count == 3 ? "phonoshape" : "classic")
                                << "\ncandidate_count: " << count
                                << "\ntheme_path: " << theme.string() << '\n';
        const auto preedit = [&] { return second.inputPanel().clientPreedit().toString(); };
        second.commits.clear();
        second.type("ni");
        const auto alternative = [&](const char *page) -> std::string {
            auto content = engine->call<INova::content>(&second);
            require(content && content->block_count == 1 && content->blocks[0].alt_count == count,
                    "The engine did not apply the configured page size");
            require(std::string_view(content->blocks[0].page).find(page) == 0, "Unexpected page number");
            return content->blocks[0].alts[0].text;
        };
        second.press(Key(FcitxKey_Tab));
        const auto initial = alternative("1/");
        second.press(Key(FcitxKey_Page_Down));
        require(alternative("2/") != initial, "Page Down did not advance the candidate list");
        second.press(Key(FcitxKey_Page_Up));
        require(alternative("1/") == initial, "Page Up did not restore the first candidate");
        second.press(Key(FcitxKey_Escape));
        second.press(Key(FcitxKey_Escape));

        second.type("nihao1");
        require(second.commits.empty() && preedit() == "你好1", "An unfocused digit selected a candidate");
        second.press(Key(FcitxKey_BackSpace));
        second.press(Key(FcitxKey_KP_3));
        require(second.commits.empty() && preedit() == "你好3", "A keypad digit escaped the input box");
        second.press(Key(FcitxKey_BackSpace));
        require(preedit() == "你好", "Backspace did not restore the previous clause");
        second.press(Key(FcitxKey_Escape));

        for (bool click : {true, false}) {
            second.commits.clear();
            second.type("ni");
            if (!click) {
                second.press(Key(FcitxKey_Tab));
            }
            const auto chosen = alternative("1/");
            if (click) {
                engine->call<INova::panelAction>(&second, NOVA_ACTION_PIN, 1);
            } else {
                second.type("1");
            }
            // A complete single word may commit immediately or stay pinned.
            if (second.commits.empty()) {
                require(preedit() == chosen, "Selecting an alternative entered a digit instead");
                second.press(Key(FcitxKey_space));
            }
            require(second.commits == std::vector<std::string>{chosen},
                    "Choosing a candidate did not commit exactly the selected word");
        }
        second.type("nihao1");
        require(preedit() == "你好1", "Clicking a candidate permanently disabled input box mode");
        second.press(Key(FcitxKey_Escape));
        std::filesystem::remove(settings);
    }
    std::cout << "Both input boxes passed keypad, page size, paging, pointer and Tab selection checks.\n";

    second.setCapabilityFlags(CapabilityFlag::Password);
    require(!second.press(Key(FcitxKey_a)), "Password input was sent to Nova");

    std::cout << "Fcitx checks passed for both entry points, live Xiaohe switching, imported Ziranma, overview key 1, Shift, Tab, click selection, "
                 "focus isolation, model loading, and password passthrough.\n";
}

} // namespace

int main() {
    char app[] = "nova-smoke";
    char disable[] = "--disable=all";
    char enable[] = "--enable=nova";
    char *args[] = {app, disable, enable, nullptr};
    Instance instance(3, args);
    instance.addonManager().registerDefaultLoader(nullptr);
    instance.eventDispatcher().schedule([&]() {
        try {
            run(instance);
            instance.exit();
        } catch (const std::exception &err) {
            std::cerr << err.what() << '\n';
            instance.exit(1);
        }
    });
    return instance.exec();
}
