/* Just the dladdr that Trellis's TRLoader.m needs, until Trellis asks Windows itself. */
#pragma once
#define NOMINMAX
#include <windows.h>
typedef struct { void *dli_fbase; } Dl_info;
static inline int dladdr(const void *address, Dl_info *info)
{
  HMODULE m = NULL;
  if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS
      | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCWSTR)address, &m)) return 0;
  info->dli_fbase = m;
  return 1;
}
