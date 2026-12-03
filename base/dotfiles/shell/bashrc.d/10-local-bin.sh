# Ensure ~/.local/bin is on PATH even for shells that skip the distro block.
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) PATH="$HOME/.local/bin:$PATH"; export PATH ;;
esac
