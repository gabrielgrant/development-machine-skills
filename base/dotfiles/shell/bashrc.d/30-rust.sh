# cargo-installed binaries (cargo install, without --root) live in
# ~/.cargo/bin. rustup itself and the cargo/rustc proxies come from Devbox
# Global (base/devbox-global/packages.txt).
case ":$PATH:" in
  *":$HOME/.cargo/bin:"*) ;;
  *) PATH="$PATH:$HOME/.cargo/bin"; export PATH ;;
esac
