"""Breaks one line at a time and expects the JVM tests to notice."""
import pathlib
import subprocess
import sys

SOURCES = pathlib.Path(
    "packages/oidc_default_store/android/src/main/kotlin/com/bdayadev/oidc/store")
APP = "packages/oidc/example/android"
KEYSTORE, PLUGIN = "Keystore.kt", "PluginValues.kt"

BREAKS = [
    (KEYSTORE, '    "Invalid key blob",\n', ""),
    (KEYSTORE, '    "Key blob corrupted",\n', ""),
    (KEYSTORE, '    "Key permanently invalidated",\n', ""),
    (KEYSTORE, '    "Key not found",\n', ""),
    (KEYSTORE, "isFromKeystore(error) && ", ""),
    (KEYSTORE, "startsWith(it)", "contains(\"\")"),
    (KEYSTORE, 'VERSION_CODES.S) "unreadable"', 'VERSION_CODES.S) "failed"'),
    (KEYSTORE, 'else "keyMissing"', 'else "unreadable"'),
    (KEYSTORE, "if (createKey) newKey(alias(number)) else existingKey(number)",
     "newKey(alias(number))"),
    (KEYSTORE, "encrypted.size < IV_SIZE + TAG_SIZE", "encrypted.size < 0"),
    (KEYSTORE, '"v1.$number"', '"v2.$number"'),
    (KEYSTORE, "error is AEADBadTagException ||\n    ", ""),
    (KEYSTORE, "    error is KeyPermanentlyInvalidatedException ||\n", ""),
    (KEYSTORE, 'if (isFromKeystore(it)) "$it" else it.javaClass.simpleName', '"$it"'),
    (KEYSTORE, "context.noBackupFilesDir", "context.filesDir"),
    (PLUGIN, "                .ifEmpty { null }\n", ""),
    (PLUGIN, "if (formats.isEmpty())", "if (false)"),
    (PLUGIN, "if (stored.isEmpty())", "if (false)"),
    (PLUGIN, "names.isEmpty() && !hasUnsavedRemoval", "names.isEmpty()"),
    (PLUGIN, "names.isEmpty() && !hasUnsavedRemoval", "false"),
    (PLUGIN, "Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(text)).toString()",
     "String(text)"),
    (PLUGIN, "data.size <= ivSize", "data.size < ivSize"),
    (PLUGIN, "startsWith(NAME_PREFIX + prefix)", "startsWith(NAME_PREFIX)"),
]


def run_tests() -> bool:
    result = subprocess.run(
        ["./gradlew", ":oidc_default_store:testDebugUnitTest", "-q"], cwd=APP,
        capture_output=True, text=True)
    output = result.stdout + result.stderr
    if "Compilation error" in output:
        print(output[-3000:])
        sys.exit("a broken line does not compile")
    return result.returncode == 0


unnoticed = []
for name, old, new in BREAKS:
    path = SOURCES / name
    original = path.read_text()
    if original.count(old) != 1:
        sys.exit(f"{name}: {old!r} is there {original.count(old)} times")
    path.write_text(original.replace(old, new))
    try:
        noticed = not run_tests()
    finally:
        path.write_text(original)
    print("noticed  " if noticed else "UNNOTICED", name, repr(old), "->", repr(new), flush=True)
    if not noticed:
        unnoticed.append(old)
if not run_tests():
    sys.exit("the restored sources fail")
sys.exit(f"{len(unnoticed)} unnoticed" if unnoticed else 0)
