"""Route Ghostty's bundled SSH functions through Gastty's shared launcher.

The embedded framework has no ghostty +ssh CLI. Only edit generated
copies and fail the build if upstream changes the expected function shape.
"""
from pathlib import Path
import re
import sys
from textwrap import indent

root = Path(sys.argv[1])


def adapt(path, declaration, invocation, body, guard=None, end="}", step="  "):
    file = root / path
    source = file.read_text()
    # Match the closing line at the declaration's indentation, including EOF.
    matches = list(re.finditer(
        rf"^(?P<pad>[ \t]*)(?P<header>{declaration})[ \t]*\n"
        rf"(?P<body>.*?)^(?P=pad){end}[ \t]*$",
        source, re.MULTILINE | re.DOTALL,
    ))
    if len(matches) != 1:
        raise ValueError(f"Expected one SSH function in {file}, found {len(matches)}")
    match = matches[0]
    lines = [line.strip() for line in match["body"].splitlines()]
    if match["body"].strip() == indent(body, match["pad"] + step).strip():
        return
    if not lines or lines.count(invocation) != 1 or lines[-1] != invocation:
        raise ValueError(f"Unexpected ghostty +ssh invocation in {file}")

    function = f'{match["header"]}\n{indent(body, step)}\n{end}'
    if guard:
        function = f"{guard}\n{indent(function, step)}\n{'end' if end == 'end' else 'fi'}"
    file.write_text(source[:match.start()] + indent(function, match["pad"]) + source[match.end():])


shell = """if [[ -n ${GHOSTTY_RESOURCES_DIR-} && -f "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" ]]; then
  /bin/bash "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" shell "$@" ||
    /bin/bash "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" ended $?
else
  command ssh "$@"
fi"""
declaration = r"function[ \t]+ssh[ \t]*\([ \t]*\)[ \t]*\{"
adapt("bash/ghostty.bash", declaration,
      '"$GHOSTTY_BIN_DIR/ghostty" +ssh "${flags[@]}" -- "$@"', shell, "if ! builtin declare -F ssh >/dev/null; then")
adapt("zsh/ghostty-integration", declaration,
      '"$GHOSTTY_BIN_DIR/ghostty" +ssh $flags -- "$@"', shell, "if (( ! $+functions[ssh] )); then")
adapt("fish/vendor_conf.d/ghostty-shell-integration.fish",
      r"function[ \t]+ssh[ \t]+--wraps=ssh[^\n]*",
      '"$GHOSTTY_BIN_DIR/ghostty" +ssh $flags -- $argv',
      """if test -n "$GHOSTTY_RESOURCES_DIR"; and test -f "$GHOSTTY_RESOURCES_DIR/../gastty-ssh"
    /bin/bash "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" shell $argv
    or /bin/bash "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" ended $status
else
    command ssh $argv
end""", "if not functions -q ssh", end="end", step="    ")
adapt("elvish/lib/ghostty-integration.elv", r"fn[ \t]+ssh-integration[ \t]+\{[ \t]*\|@args\|",
      '$ghostty +ssh $@flags -- $@args',
      """use os
if (and (has-env GHOSTTY_RESOURCES_DIR) (not-eq $E:GHOSTTY_RESOURCES_DIR "") ^
        (os:is-regular $E:GHOSTTY_RESOURCES_DIR"/../gastty-ssh")) {
  try {
    /bin/bash $E:GHOSTTY_RESOURCES_DIR"/../gastty-ssh" shell $@args
  } catch error {
    if (and (has-key $error[reason] exit-status) (eq $error[reason][exit-status] 255)) {
      /bin/bash $E:GHOSTTY_RESOURCES_DIR"/../gastty-ssh" ended 255
    } else {
      fail $error
    }
  }
} else {
  (external ssh) $@args
}""")
adapt("nushell/vendor/autoload/ghostty.nu",
      r"export[ \t]+def[ \t]+--wrapped[ \t]+ssh[ \t]+\[\.\.\.args\][ \t]*\{",
      '^$ghostty "+ssh" ...$flags "--" ...$args',
      """let resources = $env.GHOSTTY_RESOURCES_DIR? | default ""
let launcher = $resources | path join ".." "gastty-ssh"
if ($resources | is-not-empty) and ($launcher | path exists) {
  try { ^/bin/bash $launcher shell ...$args } catch {|error|
    if $error.exit_code? == 255 { ^/bin/bash $launcher ended 255 detached } else { $error.raw }
  }
} else {
  ^ssh ...$args
}""")
