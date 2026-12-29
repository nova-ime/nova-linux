#include <cmath>
#include <filesystem>
#include <iostream>
#include <stdexcept>
#include <string>

#include "tree_lm.h"

namespace {
float score(const std::string &model, const std::string &directory, bool preferGpu, bool expectGpu,
            bool integratedFirst = false) {
    nova_lm::TreeLM lm;
    if (!lm.load(model, 2, 32, directory, false, false, false, preferGpu, true, integratedFirst)) {
        throw std::runtime_error("Model did not load");
    }
    std::cout << "backend=" << lm.backend_name() << " gpu=" << lm.is_gpu() << std::endl;
    if (lm.is_gpu() != expectGpu) {
        throw std::runtime_error("Unexpected backend");
    }
    auto node = lm.add(-1, 1);
    node = lm.add(node, 2);
    lm.flush();
    const auto result = lm.logp(node, 3);
    if (!std::isfinite(result)) {
        throw std::runtime_error("Non-finite score");
    }
    return result;
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 4) {
        std::cerr << "Usage: nova-vulkan-smoke MODEL MODULE_DIRECTORY cpu|vulkan\n";
        return 2;
    }
    try {
        const auto directory = std::filesystem::absolute(argv[2]).string();
        const float cpu = score(argv[1], directory, false, false);
        const bool expectGpu = std::string(argv[3]) == "vulkan";
        const float selected = score(argv[1], directory, true, expectGpu);
        const float integrated = score(argv[1], directory, true, expectGpu, true);
        std::cout << "logp: " << cpu << ", " << selected << std::endl;
        if (std::abs(selected - cpu) > 0.35f || std::abs(integrated - cpu) > 0.35f) {
            throw std::runtime_error("Unexpected scoring difference");
        }
        if (score(argv[1], directory, false, false) != cpu) {
            throw std::runtime_error("CPU switch changed the score");
        }
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
