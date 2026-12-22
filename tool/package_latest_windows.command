#!/bin/zsh -f
# Install beside pack-windows. A symlink in Downloads resolves to this directory.
umask 077
export PATH="$HOME/my-opt-bin/bin:$PATH:/usr/local/bin"
tool="${0:A:h}"
echo 'FlClash · Windows x64 完整便携包'
if [[ ! -x "$tool/pack-windows" ]]; then
  echo "找不到本机打包器，请将 pack-windows 和本脚本放在同一目录。" >&2
elif ! command -v gh >/dev/null; then
  echo '找不到 GitHub CLI，请检查本机 gh 安装。' >&2
elif "$tool/pack-windows"; then
  exit 0
fi
if [[ -t 0 ]]; then
  read -r '?按回车关闭窗口。'
fi
exit 1
