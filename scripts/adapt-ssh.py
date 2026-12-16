"""Route Ghostty's bundled SSH functions through Gastty's shared launcher.

The embedded framework has no ghostty +ssh-cache CLI. Keep upstream shell
detection, startup and function registration. Only edit the generated copies,
and fail the build if a submodule update changes the expected function shape.
"""
from pathlib import Path
import sys

root = Path(sys.argv[1])


def adapt(path, declaration, arguments, end="}"):
    file = root / path
    source = file.read_text()
    indent = declaration[:len(declaration) - len(declaration.lstrip())]
    start = source.index(declaration + "\n") + len(declaration) + 1
    stop = source.index(f"\n{indent}{end}\n", start)
    if "+ssh-cache" not in source[start:stop]:
        raise ValueError(f"Unexpected SSH integration in {file}")
    file.write_text(source[:start] + indent + "  " + arguments + source[stop:])


bash = '/bin/bash "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" shell "$@"'
adapt("bash/ghostty.bash", "  function ssh() {", bash)
adapt("zsh/ghostty-integration", "      function ssh() {", bash)
adapt("fish/vendor_conf.d/ghostty-shell-integration.fish",
      '        function ssh --wraps=ssh --description "SSH wrapper with Ghostty integration"',
      '/bin/bash "$GHOSTTY_RESOURCES_DIR/../gastty-ssh" shell $argv', "end")
adapt("elvish/lib/ghostty-integration.elv", "  fn ssh-integration {|@args|",
      '/bin/bash $E:GHOSTTY_RESOURCES_DIR"/../gastty-ssh" shell $@args')
adapt("nushell/vendor/autoload/ghostty.nu", "  export def --wrapped ssh [...args] {",
      '^/bin/bash ($env.GHOSTTY_RESOURCES_DIR | path join ".." "gastty-ssh") shell ...$args')
