// SPDX-License-Identifier: GPL-3.0-or-later
#include "Shortcut.h"
#include "system/windows/WindowsIdentity.h"

#include <shlobj.h>
#include <propkey.h>
#include <wrl/client.h>

#include <cstdio>
#include <cwchar>

namespace fs = std::filesystem;
using Microsoft::WRL::ComPtr;

// This test must never touch the current user's Programs folder.
static bool matches(const fs::path &path, const fs::path &expected)
{
    ComPtr<IShellLinkW> link;
    ComPtr<IPersistFile> file;
    ComPtr<IPropertyStore> store;
    if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(link.GetAddressOf())))
        || FAILED(link.As(&file)) || FAILED(file->Load(path.c_str(), STGM_READ)) || FAILED(link.As(&store)))
        return false;
    wchar_t icon[MAX_PATH] {};
    int index = -1;
    if (link->GetIconLocation(icon, MAX_PATH, &index) != S_OK || index != 0 || _wcsicmp(icon, expected.c_str()) != 0)
        return false;
    PROPVARIANT id {};
    const bool valid = SUCCEEDED(store->GetValue(PKEY_AppUserModel_ID, &id))
        && id.vt == VT_LPWSTR && id.pwszVal && std::wcscmp(id.pwszVal, swiftify::windowsAppId) == 0;
    PropVariantClear(&id);
    return valid;
}

int main()
{
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 1;
    wchar_t self[MAX_PATH] {};
    const DWORD length = GetModuleFileNameW(nullptr, self, MAX_PATH);
    if (!length || length >= MAX_PATH) return 1;

    const auto root = fs::temp_directory_path() / (L"Material Audio テスト " + std::to_wstring(GetCurrentProcessId()));
    if (!fs::create_directory(root)) return 1;
    const auto link = root / L"Material Audio.lnk";
    const auto other = root / L"other.exe";
    // A second file exercises the distinct icon path without needing installed assets.
    fs::copy_file(self, other);
    const bool passed = SUCCEEDED(writeShortcut(link, self, self)) && matches(link, self)
        && SUCCEEDED(writeShortcut(link, self, other)) && matches(link, other)
        && writeShortcut(link, other, self) == HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS)
        && writeShortcut(link, self, root / L"missing.ico") == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)
        && matches(link, other)
        && SUCCEEDED(writeShortcut(link, self, self)) && matches(link, self);
    fs::remove(link);
    fs::remove(other);
    fs::remove(root);
    CoUninitialize();
    if (!passed) std::fputs("Shortcut round trip or collision protection failed.\n", stderr);
    return passed ? 0 : 1;
}
