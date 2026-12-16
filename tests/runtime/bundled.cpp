// SPDX-License-Identifier: MIT
#include <MFXSwitchRuntime/MFXSwitchRuntime.h>
#include <cassert>
#include <cstring>

int main(int argc, char **) {
    MFXSwitchInitializeWithoutProvider();
    if (argc == 1) {
        assert(!MFXSwitchGetModelCount());
        assert(!MFXSwitchSelectModel("mfx.amd.fsr.4.1.1"));
        assert(MFXSwitchSelectModel("system"));
        return 0;
    }
    assert(MFXSwitchGetModelCount() == 2);
    assert(MFXSwitchGetModelCountEx(MFXSwitchSourceProvider) == 0);
    assert(!strcmp(MFXSwitchGetModel(0)->identifier, "mfx.amd.fsr.4.1.1"));
    assert(!MFXSwitchSelectModel("fsr.4.1.2.rg"));
    assert(!MFXSwitchSelectModel("mfx.amd.fsr.4.1.2"));
    assert(MFXSwitchSelectModel("fsr.4.1.1.rg"));
    assert(MFXSwitchGetModelSource(1) == MFXSwitchSourceBundled);
}
