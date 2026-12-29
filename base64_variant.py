"""Changes the plugin's keyring class to store Base64 of its JSON, and to read both."""

import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as file:
    text = file.read()


def replace(old, new):
    global text
    if text.count(old) != 1:
        raise SystemExit(f"expected exactly one {old!r}, found {text.count(old)}")
    text = text.replace(old, new)


replace(
    "const std::string output = value.dump();",
    "const std::string json = value.dump();\n"
    "    g_autofree gchar *encoded = g_base64_encode(\n"
    "        reinterpret_cast<const guchar *>(json.data()), json.size());\n"
    "    const std::string output = encoded;",
)
replace(
    "value = nlohmann::json::parse(result);",
    "if (result[0] == '{') {\n"
    "        value = nlohmann::json::parse(result);\n"
    "      } else {\n"
    "        gsize length = 0;\n"
    "        g_autofree guchar *decoded = g_base64_decode(result, &length);\n"
    "        value = nlohmann::json::parse(decoded, decoded + length);\n"
    "      }",
)
with open(path, "w", encoding="utf-8") as file:
    file.write(text)
