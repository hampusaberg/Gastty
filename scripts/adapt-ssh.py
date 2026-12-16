"""Route Ghostty's bundled SSH functions through Gastty's shared launcher.

The embedded framework has no ghostty +ssh-cache CLI. Only edit generated
copies and fail the build if upstream changes the expected function shape.
"""
from pathlib import Path
import re
import sys
from textwrap import indent

root = Path(sys.argv[1])


def adapt(path, declaration, body, guard=None, end="}", step="  "):
    file = root / path
    source = file.read_text()
    # Match the closing line at the declaration's indentation, including EOF.
    match = re.search(
        rf"^(?P<pad>[ \t]*)(?P<header>{declaration})[ \t]*\n"
        rf"(?P<body>.*?)^(?P=pad){end}[ \t]*$",
        source, re.MULTILINE | re.DOTALL,
    )
    if not match:
        raise ValueError(f"Missing SSH function in {file}")
    if "gastty-ssh" in match["body"]:
        return
    if "+ssh-cache" not in match["body"]:
        raise ValueError(f"Unexpected SSH integration in {file}")

    function = f'{match["header"]}\n{indent(body, step)}\n{end}'
    if guard:
        function = f"{guard}\n{indent(function, step)}\n{'end' if end == 'end' else 'fi'}"
    file.write_text(source[:match.start()] + indent(function, match["pad"]) + source[match.end():])


shell = """if [[ -n ${GHOSTTY_RESOURCES_DIR-} && -f "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" ]]; then
  /bin/bash "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" shell "$@"
else
  command ssh "$@"
fi"""
declaration = r"function[ \t]+ssh[ \t]*\([ \t]*\)[ \t]*\{"
adapt("bash/ghostty.bash", declaration, shell, "if ! builtin declare -F ssh >/dev/null; then")
adapt("zsh/ghostty-integration", declaration, shell, "if (( ! $+functions[ssh] )); then")
adapt("fish/vendor_conf.d/ghostty-shell-integration.fish",
      r"function[ \t]+ssh[ \t]+--wraps=ssh[^\n]*",
      """if test -n "$GHOSTTY_RESOURCES_DIR"; and test -f "$GHOSTTY_RESOURCES_DIR/../gastty-ssh"
    /bin/bash "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" shell $argv
else
    command ssh $argv
end""", "if not functions -q ssh", end="end", step="    ")
adapt("elvish/lib/ghostty-integration.elv", r"fn[ \t]+ssh-integration[ \t]+\{[ \t]*\|@args\|",
      """use os
if (and (has-env GHOSTTY_RESOURCES_DIR) (not-eq $E:GHOSTTY_RESOURCES_DIR "") ^
        (os:is-regular $E:GHOSTTY_RESOURCES_DIR"/../gastty-ssh")) {
  /bin/bash $E:GHOSTTY_RESOURCES_DIR"/../gastty-ssh" shell $@args
} else {
  (external ssh) $@args
}""")
adapt("nushell/vendor/autoload/ghostty.nu",
      r"export[ \t]+def[ \t]+--wrapped[ \t]+ssh[ \t]+\[\.\.\.args\][ \t]*\{",
      """let resources = $env.GHOSTTY_RESOURCES_DIR? | default ""
let launcher = $resources | path join ".." "gastty-ssh"
if ($resources | is-not-empty) and ($launcher | path exists) {
  ^/bin/bash $launcher shell ...$args
} else {
  ^ssh ...$args
}""")
