// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <windows.h>
#include <filesystem>

HRESULT writeShortcut(const std::filesystem::path &destination, const std::filesystem::path &player,
                      const std::filesystem::path &icon);
