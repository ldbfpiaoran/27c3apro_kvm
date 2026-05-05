#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

namespace {

constexpr size_t kSourceClientBytes = 4096;

template <typename T>
T must_symbol(void* handle, const char* name) {
  void* sym = dlsym(handle, name);
  if (!sym) {
    fprintf(stderr, "missing symbol %s: %s\n", name, dlerror());
    exit(2);
  }
  return reinterpret_cast<T>(sym);
}

void usage(const char* argv0) {
  fprintf(stderr,
          "usage:\n"
          "  %s get\n"
          "  %s set-hub <mode>\n"
          "  %s set-alt <mode>\n"
          "  %s hub-id <tv_source>\n"
          "\n"
          "modes are vendor enums; use only in a controlled rollback test.\n",
          argv0, argv0, argv0, argv0);
}

long parse_long(const char* s) {
  char* end = nullptr;
  long value = strtol(s, &end, 0);
  if (!s[0] || (end && *end)) {
    fprintf(stderr, "invalid number: %s\n", s);
    exit(2);
  }
  return value;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    usage(argv[0]);
    return 2;
  }

  void* lib = dlopen("librtk_tvsystem.so", RTLD_NOW);
  if (!lib) {
    lib = dlopen("/vendor/lib/librtk_tvsystem.so", RTLD_NOW);
  }
  if (!lib) {
    fprintf(stderr, "dlopen librtk_tvsystem.so failed: %s\n", dlerror());
    return 1;
  }

  using Ctor = void (*)(void*);
  using Dtor = void (*)(void*);
  using Attach = int (*)(void*);
  using Disconnect = void (*)(void*);
  using SetMode = int (*)(void*, int);
  using GetMode = int (*)(void*);
  using GetHubId = int (*)(void*, int);

  Ctor ctor = must_symbol<Ctor>(lib, "_ZN7android12SourceClientC1Ev");
  Dtor dtor = must_symbol<Dtor>(lib, "_ZN7android12SourceClientD1Ev");
  Attach attach = must_symbol<Attach>(lib, "_ZN7android12SourceClient6attachEv");
  Disconnect disconnect = must_symbol<Disconnect>(lib, "_ZN7android12SourceClient10disconnectEv");
  SetMode set_usb_hub = must_symbol<SetMode>(lib, "_ZN7android12SourceClient13SetUsbHubModeE12USB_HUB_MODE");
  GetMode get_usb_hub = must_symbol<GetMode>(lib, "_ZN7android12SourceClient13GetUsbHubModeEv");
  SetMode set_usb_c_alt = must_symbol<SetMode>(lib, "_ZN7android12SourceClient14SetUsbCAltModeE13USBC_ALT_MODE");
  GetMode get_usb_c_alt = must_symbol<GetMode>(lib, "_ZN7android12SourceClient14GetUsbCAltModeEv");
  GetHubId get_hub_id = must_symbol<GetHubId>(lib, "_ZN7android12SourceClient8GetHubIdE9TV_SOURCE");

  alignas(16) unsigned char source_client[kSourceClientBytes];
  memset(source_client, 0, sizeof(source_client));
  ctor(source_client);

  int rc = 0;
  int attached = attach(source_client);
  printf("attach=%d\n", attached);

  const char* cmd = argv[1];
  if (!strcmp(cmd, "get")) {
    printf("usb_hub_mode=%d\n", get_usb_hub(source_client));
    printf("usb_c_alt_mode=%d\n", get_usb_c_alt(source_client));
  } else if (!strcmp(cmd, "set-hub") && argc == 3) {
    int mode = static_cast<int>(parse_long(argv[2]));
    printf("set_usb_hub_mode(%d)=%d\n", mode, set_usb_hub(source_client, mode));
    printf("usb_hub_mode=%d\n", get_usb_hub(source_client));
  } else if (!strcmp(cmd, "set-alt") && argc == 3) {
    int mode = static_cast<int>(parse_long(argv[2]));
    printf("set_usb_c_alt_mode(%d)=%d\n", mode, set_usb_c_alt(source_client, mode));
    printf("usb_c_alt_mode=%d\n", get_usb_c_alt(source_client));
  } else if (!strcmp(cmd, "hub-id") && argc == 3) {
    int source = static_cast<int>(parse_long(argv[2]));
    printf("hub_id(%d)=%d\n", source, get_hub_id(source_client, source));
  } else {
    usage(argv[0]);
    rc = 2;
  }

  disconnect(source_client);
  dtor(source_client);
  dlclose(lib);
  return rc;
}
