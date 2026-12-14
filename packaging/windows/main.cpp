// SPDX-License-Identifier: GPL-3.0-or-later
#include "Shortcut.h"

#include <shlobj.h>

#include <cstdio>
#include <string_view>

namespace fs = std::filesystem;

int main(int argc, char **argv)
{
    const std::string_view option = argc == 2 ? argv[1] : "";
    if (option != "--default" && option != "--alternate") {
        std::fputs("Usage: material-audio-shortcut.exe --default | --alternate\n"
                   "Creates or updates your Material Audio Start menu shortcut.\n", stderr);
        return 2;
    }

    wchar_t self[MAX_PATH];
    const DWORD count = GetModuleFileNameW(nullptr, self, MAX_PATH);
    if (!count || count >= MAX_PATH) {
        std::fputs("Cannot locate the program. Try extracting the ZIP to a shorter path.\n", stderr);
        return 1;
    }
    const auto bin = fs::path(self).parent_path();
    const auto player = bin / L"swiftify.exe";
    const auto icon = option == "--default" ? player : bin / L"material-audio-alternate.ico";

    HRESULT result = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (SUCCEEDED(result)) {
        PWSTR programs = nullptr;
        result = SHGetKnownFolderPath(FOLDERID_Programs, KF_FLAG_CREATE, nullptr, &programs);
        if (SUCCEEDED(result))
            result = writeShortcut(fs::path(programs) / L"Material Audio.lnk", player, icon);
        CoTaskMemFree(programs);
        CoUninitialize();
    }
    if (result == HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS)) {
        std::fputs("An unrelated Material Audio shortcut already exists. Rename it first.\n", stderr);
    } else if (result == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)) {
        std::fputs("Missing player or icon. Extract the entire ZIP before running this command.\n", stderr);
    } else if (FAILED(result)) {
        std::fprintf(stderr, "Cannot save the Start menu shortcut (0x%08lx).\n", static_cast<unsigned long>(result));
    } else {
        std::puts("Material Audio shortcut saved. Existing taskbar pins were not changed.");
    }
    return FAILED(result) ? 1 : 0;
}
