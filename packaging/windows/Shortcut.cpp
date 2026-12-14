// SPDX-License-Identifier: GPL-3.0-or-later
#include "Shortcut.h"
#include "system/windows/WindowsIdentity.h"

#include <shlobj.h>
#include <initguid.h>
#include <propkey.h>
#include <propvarutil.h>
#include <wrl/client.h>

#include <cwchar>

namespace fs = std::filesystem;
using Microsoft::WRL::ComPtr;

namespace {

bool belongsToPlayer(IShellLinkW &link, IPropertyStore &store, const fs::path &player)
{
    wchar_t target[MAX_PATH] {};
    if (link.GetPath(target, MAX_PATH, nullptr, 0) != S_OK || _wcsicmp(target, player.c_str()) != 0)
        return false;
    PROPVARIANT id {};
    const bool matches = SUCCEEDED(store.GetValue(PKEY_AppUserModel_ID, &id))
        && id.vt == VT_LPWSTR && id.pwszVal && std::wcscmp(id.pwszVal, swiftify::windowsAppId) == 0;
    PropVariantClear(&id);
    return matches;
}

} // namespace

HRESULT writeShortcut(const fs::path &destination, const fs::path &player, const fs::path &icon)
{
    std::error_code error;
    if (!fs::is_regular_file(player, error) || !fs::is_regular_file(icon, error))
        return HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
    if (destination.native().size() >= MAX_PATH || icon.native().size() >= MAX_PATH || player.native().size() >= MAX_PATH)
        return HRESULT_FROM_WIN32(ERROR_FILENAME_EXCED_RANGE);

    ComPtr<IShellLinkW> link;
    ComPtr<IPersistFile> file;
    ComPtr<IPropertyStore> store;
    HRESULT hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(link.GetAddressOf()));
    if (FAILED(hr)) return hr;
    if (FAILED(hr = link.As(&file))) return hr;

    const DWORD attributes = GetFileAttributesW(destination.c_str());
    const bool exists = attributes != INVALID_FILE_ATTRIBUTES;
    if (exists) {
        // No replacement of other installations, user shortcuts or reparse points.
        if ((attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))
            || FAILED(file->Load(destination.c_str(), STGM_READ))
            || FAILED(link.As(&store)) || !belongsToPlayer(*link.Get(), *store.Get(), player))
            return HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS);
    } else {
        const DWORD failure = GetLastError();
        if (failure != ERROR_FILE_NOT_FOUND) return HRESULT_FROM_WIN32(failure);
        if (FAILED(hr = link->SetPath(player.c_str()))) return hr;
        if (FAILED(hr = link->SetWorkingDirectory(player.parent_path().c_str()))) return hr;
        if (FAILED(hr = link->SetDescription(L"Material Audio"))) return hr;
        if (FAILED(hr = link.As(&store))) return hr;
        PROPVARIANT id {};
        if (FAILED(hr = InitPropVariantFromString(swiftify::windowsAppId, &id))) return hr;
        hr = store->SetValue(PKEY_AppUserModel_ID, id);
        PropVariantClear(&id);
        if (FAILED(hr)) return hr;
        if (FAILED(hr = store->Commit())) return hr;
    }
    if (FAILED(hr = link->SetIconLocation(icon.c_str(), 0))) return hr;

    // Finish writing before replacing a working shortcut. Never follow a symlink
    // or overwrite a file that appeared during a first-time installation.
    GUID unique {};
    if (FAILED(hr = CoCreateGuid(&unique))) return hr;
    wchar_t name[40];
    if (!StringFromGUID2(unique, name, 40)) return E_FAIL;
    auto staged = destination.parent_path() / name;
    staged += L".lnk";
    if (staged.native().size() >= MAX_PATH) return HRESULT_FROM_WIN32(ERROR_FILENAME_EXCED_RANGE);
    hr = file->Save(staged.c_str(), FALSE);
    store.Reset();
    file.Reset();
    link.Reset();
    if (SUCCEEDED(hr) && !MoveFileExW(staged.c_str(), destination.c_str(), exists ? MOVEFILE_REPLACE_EXISTING : 0))
        hr = HRESULT_FROM_WIN32(GetLastError());
    if (FAILED(hr)) {
        DeleteFileW(staged.c_str());
        return hr;
    }
    SHChangeNotify(exists ? SHCNE_UPDATEITEM : SHCNE_CREATE, SHCNF_PATHW, destination.c_str(), nullptr);
    return S_OK;
}
