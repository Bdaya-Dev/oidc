// The plugin's own keyring class without Flutter, set up as the plugin does it.
// `write <key> <file with the value>` prints same, empty or different, read back
// in the same process. `read <key>` prints the value.
#include SECRET_HEADER

#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <iterator>

static SecretStorage keyring;

int main(int argc, char **argv) {
  if (argc < 3) {
    return 2;
  }
  keyring.setLabel("com.example.native_probe/FlutterSecureStorage");
  keyring.addAttribute("account", "com.example.native_probe.secureStorage");
  try {
    if (strcmp(argv[1], "write") == 0) {
      std::ifstream file(argv[3], std::ios::binary);
      const std::string value((std::istreambuf_iterator<char>(file)),
                              std::istreambuf_iterator<char>());
      keyring.addItem(argv[2], value.c_str());
      const std::string back = keyring.getItem(argv[2]);
      std::cout << (back == value ? "same" : back.empty() ? "empty" : "different");
    } else {
      std::cout << keyring.getItem(argv[2]);
    }
  } catch (const std::exception &e) {
    std::cerr << e.what();
    return 3;
  }
  return 0;
}
