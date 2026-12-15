// SPDX-License-Identifier: MIT
// Build-time only. Generate Swift literals from the bundled runtime's catalog.
#define MFXSWITCH_BUNDLED_FSR4 1
#include "../../src/live/mfxswitch_models.h"
#include <iomanip>
#include <iostream>

int main() {
    for (const auto &entry : models) {
        const auto &model = entry.model;
        std::cout << "        BundledModel(id: " << std::quoted(model.identifier)
                  << ", name: " << std::quoted(model.name) << "),\n";
    }
}
