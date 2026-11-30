#!/usr/bin/env bash
#
# bin/vscode-tutor のスモークテスト
#
# 本物の VS Code は起動せず、VSCODE_BIN に偽の CLI を渡して「渡された引数」と「work/ の中身」を検証します。
# リポジトリの work/ には触れないよう、一時ディレクトリに bin/ と tutor/ をコピーして実行します。
#
# 使い方: test/smoke.sh

set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# macOS の /var は /private/var へのシンボリックリンクなので、起動スクリプト（cd -P）と同じ実パスにそろえる
tmp="$(cd -P "$(mktemp -d)" && pwd)"
trap 'rm -rf "$tmp"' EXIT

root="$tmp/repo"
mkdir "$root"
cp -R "$repo/bin" "$repo/tutor" "$root/"
launcher="$root/bin/vscode-tutor"
work="$root/work"
work_marker="$work/.vscode/.vscode-tutor-work"

# 偽の code CLI: --list-extensions には FAKE_EXTENSIONS_FILE の中身を返し、それ以外は引数を1行ずつ記録する。
# exec cat にしているのは、読み手が先に閉じたときに本物の CLI と同様に SIGPIPE で失敗させるため。
fake_code="$tmp/fake-code"
cat >"$fake_code" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--list-extensions" ]; then
  exec cat "${FAKE_EXTENSIONS_FILE:-/dev/null}"
fi
printf '%s\n' "$@" >"$FAKE_ARGS_LOG"
EOF
chmod +x "$fake_code"

export VSCODE_BIN="$fake_code"
export FAKE_ARGS_LOG="$tmp/args.log"
unset FAKE_EXTENSIONS_FILE

failures=0
out=""
status=0

pass() { printf 'ok   - %s\n' "$1"; }
fail() {
  printf 'FAIL - %s (終了コード: %s)\n' "$1" "$status" >&2
  printf '%s\n' "$out" | sed 's/^/       | /' >&2
  failures=$((failures + 1))
}

# コマンドを実行し、出力（stdout + stderr）を $out、終了コードを $status に入れる
run() {
  rm -f "$FAKE_ARGS_LOG"
  status=0
  out="$("$@" 2>&1)" || status=$?
}

contains() {
  case "$1" in
    *"$2"*) return 0 ;;
  esac
  return 1
}

# 偽の CLI に渡された引数が期待どおりか
args_are() {
  [ -f "$FAKE_ARGS_LOG" ] && [ "$(cat "$FAKE_ARGS_LOG")" = "$(printf '%s\n' "$@")" ]
}

work_is_fresh() {
  [ -d "$work" ] && [ ! -L "$work" ] &&
    [ -d "$work/.vscode" ] && [ ! -L "$work/.vscode" ] &&
    [ -f "$work_marker" ] && [ ! -L "$work_marker" ] && [ -s "$work_marker" ] &&
    [ -z "$(find "$root" -maxdepth 1 -name '.vscode-tutor-work.*')" ] &&
    diff -r -x ".vscode-tutor-work" "$root/tutor" "$work" >/dev/null
}

# --- オプション -------------------------------------------------------------

run "$launcher" --help
if [ "$status" -eq 0 ] && contains "$out" "使い方: vscode-tutor" && [ ! -e "$work" ]; then
  pass "--help で使い方を表示する"
else
  fail "--help で使い方を表示する"
fi

run "$launcher" --bogus
if [ "$status" -eq 1 ] && contains "$out" "不明なオプションです: --bogus" && [ ! -e "$work" ]; then
  pass "不明なオプションはエラーになる"
else
  fail "不明なオプションはエラーになる"
fi

run env VSCODE_BIN="$tmp/no-such-code" "$launcher"
if [ "$status" -eq 1 ] && contains "$out" "VSCODE_BIN に指定されたコマンドが見つかりません" && [ ! -e "$work" ]; then
  pass "VSCODE_BIN が見つからなければ、何もせずにエラーになる"
else
  fail "VSCODE_BIN が見つからなければ、何もせずにエラーになる"
fi

# --- 作業フォルダ -----------------------------------------------------------

run "$launcher"
if [ "$status" -eq 0 ] && work_is_fresh && args_are --new-window "$work" "$work/tutor.txt"; then
  pass "教材を work/ にコピーして新しいウィンドウで開く"
else
  fail "教材を work/ にコピーして新しいウィンドウで開く"
fi

echo "dirty" >>"$work/tutor.txt"
touch "$work/leftover.txt"
run "$launcher"
if [ "$status" -eq 0 ] && work_is_fresh && contains "$out" "注意: 前回の VS Code Tutor ウィンドウ"; then
  pass "再実行すると work/ がまっさらに戻り、注意が表示される"
else
  fail "再実行すると work/ がまっさらに戻り、注意が表示される"
fi

run "$launcher" --clean
if [ "$status" -eq 0 ] && args_are --profile vscode-tutor --new-window "$work" "$work/tutor.txt"; then
  pass "--clean で専用プロファイルを指定する"
else
  fail "--clean で専用プロファイルを指定する"
fi

# --- Vim 拡張機能の検出 -----------------------------------------------------

extensions="$tmp/extensions.txt"
export FAKE_EXTENSIONS_FILE="$extensions"

printf '%s\n' ms-python.python esbenp.prettier-vscode >"$extensions"
run "$launcher"
if [ "$status" -eq 0 ] && ! contains "$out" "ヒント:"; then
  pass "キーバインド拡張が無ければヒントを出さない"
else
  fail "キーバインド拡張が無ければヒントを出さない"
fi

for ext in vscodevim.vim asvetliakov.vscode-neovim; do
  printf '%s\n' ms-python.python "$ext" >"$extensions"
  run "$launcher"
  if [ "$status" -eq 0 ] && contains "$out" "ヒント: Vim"; then
    pass "$ext を検出してヒントを出す"
  else
    fail "$ext を検出してヒントを出す"
  fi
done

# 一覧の先頭で一致し、残りの出力がパイプに収まらない場合でも検出できること（pipefail と SIGPIPE の回帰テスト）
{
  echo vscodevim.vim
  seq 1 20000 | sed 's/^/publisher.extension-/'
} >"$extensions"
run "$launcher"
if [ "$status" -eq 0 ] && contains "$out" "ヒント: Vim"; then
  pass "拡張機能が大量にあっても検出できる"
else
  fail "拡張機能が大量にあっても検出できる"
fi

echo vscodevim.vim >"$extensions"
run "$launcher" --clean
if [ "$status" -eq 0 ] && ! contains "$out" "ヒント:"; then
  pass "--clean のときはヒントを出さない"
else
  fail "--clean のときはヒントを出さない"
fi

unset FAKE_EXTENSIONS_FILE

# --- 起動のされ方 -----------------------------------------------------------

# PATH 上のディレクトリから相対パスのシンボリックリンクを2段たどって起動されるケース
mkdir "$tmp/links"
ln -s ../repo/bin/vscode-tutor "$tmp/links/vscode-tutor-rel"
ln -s vscode-tutor-rel "$tmp/links/vscode-tutor"
rm -rf "$work"
run "$tmp/links/vscode-tutor"
if [ "$status" -eq 0 ] && work_is_fresh && args_are --new-window "$work" "$work/tutor.txt"; then
  pass "シンボリックリンク経由でも本体の場所を解決する"
else
  fail "シンボリックリンク経由でも本体の場所を解決する"
fi

# --- 必須教材の欠落チェック -------------------------------------------------

broken="$tmp/broken"
mkdir -p "$broken/bin" "$broken/work"
cp "$launcher" "$broken/bin/"
touch "$broken/work/keep.txt"
run "$broken/bin/vscode-tutor"
if [ "$status" -eq 1 ] &&
  contains "$out" "教材が見つかりません: $broken/tutor/tutor.txt" &&
  contains "$out" "教材が見つかりません: $broken/tutor/practice.js" &&
  contains "$out" "教材が見つかりません: $broken/tutor/.vscode/settings.json" &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  [ -f "$broken/work/keep.txt" ] &&
  [ -z "$(find "$broken" -maxdepth 1 -name '.vscode-tutor-work.*')" ]; then
  pass "教材が無ければ、work/ を消さずにすべての不足パスを出してエラーになる"
else
  fail "教材が無ければ、work/ を消さずにすべての不足パスを出してエラーになる"
fi

case_idx=0
for missing_rel in tutor.txt practice.js .vscode/settings.json; do
  case_idx=$((case_idx + 1))

  # work/ が存在しない状態での単独欠落
  case_root="$tmp/missing-fresh-$case_idx"
  mkdir "$case_root"
  cp -R "$repo/bin" "$repo/tutor" "$case_root/"
  rm -f "$case_root/tutor/$missing_rel"

  run "$case_root/bin/vscode-tutor"
  if [ "$status" -eq 1 ] &&
    [ "$out" = "教材が見つかりません: $case_root/tutor/$missing_rel" ] &&
    [ ! -e "$FAKE_ARGS_LOG" ] &&
    [ ! -e "$case_root/work" ] &&
    [ -z "$(find "$case_root" -maxdepth 1 -name '.vscode-tutor-work.*')" ]; then
    pass "work/ 未作成時に tutor/$missing_rel が欠けていれば work/ を作らず終了する"
  else
    fail "work/ 未作成時に tutor/$missing_rel が欠けていれば work/ を作らず終了する"
  fi

  # 既存の管理下 work/ がある状態での単独欠落
  case_root="$tmp/missing-existing-$case_idx"
  mkdir "$case_root"
  cp -R "$repo/bin" "$repo/tutor" "$case_root/"
  run "$case_root/bin/vscode-tutor"
  if [ "$status" -ne 0 ]; then
    fail "事前準備（tutor/$missing_rel 欠落テスト用の work/ 作成）"
    continue
  fi
  printf 'keep edit\n' >>"$case_root/work/tutor.txt"
  printf 'keep memo\n' >"$case_root/work/memo.txt"
  rm -f "$case_root/tutor/$missing_rel"

  run "$case_root/bin/vscode-tutor"
  if [ "$status" -eq 1 ] &&
    [ "$out" = "教材が見つかりません: $case_root/tutor/$missing_rel" ] &&
    [ ! -e "$FAKE_ARGS_LOG" ] &&
    [ -f "$case_root/work/.vscode/.vscode-tutor-work" ] &&
    contains "$(cat "$case_root/work/tutor.txt")" "keep edit" &&
    [ "$(cat "$case_root/work/memo.txt")" = "keep memo" ] &&
    [ -f "$case_root/work/practice.js" ] &&
    [ -f "$case_root/work/.vscode/settings.json" ] &&
    [ -z "$(find "$case_root" -maxdepth 1 -name '.vscode-tutor-work.*')" ]; then
    pass "管理下 work/ がある状態で tutor/$missing_rel が欠けていれば work/ を保持して終了する"
  else
    fail "管理下 work/ がある状態で tutor/$missing_rel が欠けていれば work/ を保持して終了する"
  fi
done

# --- 未管理の work/ の保護 ---------------------------------------------------

rm -rf "$work"
mkdir -p "$work"
printf 'important\n' >"$work/notes.txt"
run "$launcher"
if [ "$status" -eq 1 ] &&
  contains "$out" "確認できませんでした" &&
  contains "$out" "mv '$work' <退避先パス>" &&
  ! contains "$out" "注意: 前回の VS Code Tutor ウィンドウ" &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  [ -f "$work/notes.txt" ] &&
  [ "$(cat "$work/notes.txt")" = "important" ] &&
  [ ! -e "$work/tutor.txt" ] &&
  [ ! -e "$work_marker" ]; then
  pass "既存の work/notes.txt は削除・変更されず退避案内付きで終了する"
else
  fail "既存の work/notes.txt は削除・変更されず退避案内付きで終了する"
fi

run "$launcher" --clean
if [ "$status" -eq 1 ] &&
  contains "$out" "確認できませんでした" &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  [ "$(cat "$work/notes.txt")" = "important" ]; then
  pass "--clean 付きでも未管理の work/ は削除せずに終了する"
else
  fail "--clean 付きでも未管理の work/ は削除せずに終了する"
fi

# 退避したあとなら新規作成でき、再実行でリセットされる
mv "$work" "$tmp/work.backup"
run "$launcher"
if [ "$status" -eq 0 ] && work_is_fresh && [ "$(cat "$tmp/work.backup/notes.txt")" = "important" ]; then
  pass "未管理の work/ を退避したあとは作業コピーを作成できる"
else
  fail "未管理の work/ を退避したあとは作業コピーを作成できる"
fi

echo "dirty" >>"$work/tutor.txt"
printf 'temporary\n' >"$work/notes.txt"
run "$launcher"
if [ "$status" -eq 0 ] &&
  work_is_fresh &&
  [ ! -e "$work/notes.txt" ] &&
  contains "$out" "注意: 前回の VS Code Tutor ウィンドウ"; then
  pass "管理下の作業コピーは従来どおり再実行でリセットされる"
else
  fail "管理下の作業コピーは従来どおり再実行でリセットされる"
fi

# 旧版が作成したマーカーなしの作業コピーも自動削除しない
rm -rf "$work"
cp -R "$root/tutor" "$work"
echo "legacy edit" >>"$work/tutor.txt"
run "$launcher"
if [ "$status" -eq 1 ] &&
  contains "$out" "確認できませんでした" &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  contains "$(cat "$work/tutor.txt")" "legacy edit" &&
  [ ! -e "$work_marker" ]; then
  pass "旧版相当のマーカーなし work/ は自動削除せず保持する"
else
  fail "旧版相当のマーカーなし work/ は自動削除せず保持する"
fi

# work が通常ファイルの場合も上書き・削除しない
rm -rf "$work"
printf 'plain file\n' >"$work"
run "$launcher"
if [ "$status" -eq 1 ] &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  [ -f "$work" ] &&
  [ ! -L "$work" ] &&
  [ "$(cat "$work")" = "plain file" ]; then
  pass "通常ファイルの work は削除せずにエラー終了する"
else
  fail "通常ファイルの work は削除せずにエラー終了する"
fi

# work がシンボリックリンクの場合（リンク先にマーカーがあっても）拒否する
rm -rf "$work"
mkdir -p "$tmp/real-work/.vscode"
printf 'Created by bin/vscode-tutor.\n' >"$tmp/real-work/.vscode/.vscode-tutor-work"
printf 'keep\n' >"$tmp/real-work/keep.txt"
ln -s "$tmp/real-work" "$work"
run "$launcher"
if [ "$status" -eq 1 ] &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  [ -L "$work" ] &&
  [ "$(cat "$tmp/real-work/keep.txt")" = "keep" ]; then
  pass "シンボリックリンクの work はリンク先にマーカーがあっても削除しない"
else
  fail "シンボリックリンクの work はリンク先にマーカーがあっても削除しない"
fi

# work/.vscode がシンボリックリンクの場合も拒否する
rm -rf "$work"
mkdir -p "$work"
printf 'keep\n' >"$work/notes.txt"
ln -s "$tmp/real-work/.vscode" "$work/.vscode"
run "$launcher"
if [ "$status" -eq 1 ] &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  [ -L "$work/.vscode" ] &&
  [ "$(cat "$work/notes.txt")" = "keep" ]; then
  pass "work/.vscode がシンボリックリンクの場合は削除しない"
else
  fail "work/.vscode がシンボリックリンクの場合は削除しない"
fi

# マーカーファイル自体がシンボリックリンクの場合も拒否する
rm -rf "$work"
mkdir -p "$work/.vscode"
printf 'keep\n' >"$work/notes.txt"
ln -s "$tmp/real-work/.vscode/.vscode-tutor-work" "$work_marker"
run "$launcher"
if [ "$status" -eq 1 ] &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  [ -L "$work_marker" ] &&
  [ "$(cat "$work/notes.txt")" = "keep" ]; then
  pass "マーカーファイルがシンボリックリンクの場合は削除しない"
else
  fail "マーカーファイルがシンボリックリンクの場合は削除しない"
fi

# リンク切れのシンボリックリンクも削除しない
rm -rf "$work"
ln -s "$tmp/missing-target" "$work"
run "$launcher"
if [ "$status" -eq 1 ] && [ ! -e "$FAKE_ARGS_LOG" ] && [ -L "$work" ]; then
  pass "リンク切れシンボリックリンクの work も削除せずにエラー終了する"
else
  fail "リンク切れシンボリックリンクの work も削除せずにエラー終了する"
fi

# パスに空白・$・シングルクォートが含まれていても安全にクォートされた案内を出す
odd_root="$tmp/odd's \$dir"
mkdir -p "$odd_root/work"
cp -R "$repo/bin" "$repo/tutor" "$odd_root/"
printf 'keep\n' >"$odd_root/work/notes.txt"
expected_quoted_work="'$tmp/odd'\''s \$dir/work'"
run "$odd_root/bin/vscode-tutor"
if [ "$status" -eq 1 ] &&
  contains "$out" "mv $expected_quoted_work <退避先パス>" &&
  [ "$(cat "$odd_root/work/notes.txt")" = "keep" ]; then
  pass "特殊文字を含むパスでも安全にクォートされた退避案内を出す"
else
  fail "特殊文字を含むパスでも安全にクォートされた退避案内を出す"
fi

# コピー処理が失敗しても一時ディレクトリやマーカーなしの work/ を残さない
failing_cp_bin="$tmp/failing-cp-bin"
mkdir "$failing_cp_bin"
cat >"$failing_cp_bin/cp" <<'EOF'
#!/usr/bin/env bash
echo "simulated cp failure" >&2
exit 1
EOF
chmod +x "$failing_cp_bin/cp"

rm -rf "$work"
run env PATH="$failing_cp_bin:$PATH" "$launcher"
if [ "$status" -ne 0 ] &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  [ ! -e "$work" ] &&
  [ -z "$(find "$root" -maxdepth 1 -name '.vscode-tutor-work.*')" ]; then
  pass "初回コピー失敗時は一時ディレクトリもマーカーなし work/ も残さない"
else
  fail "初回コピー失敗時は一時ディレクトリもマーカーなし work/ も残さない"
fi

run "$launcher"
printf 'keep on failure\n' >"$work/memo.txt"
run env PATH="$failing_cp_bin:$PATH" "$launcher"
if [ "$status" -ne 0 ] &&
  [ ! -e "$FAKE_ARGS_LOG" ] &&
  [ -f "$work_marker" ] &&
  [ "$(cat "$work/memo.txt")" = "keep on failure" ] &&
  [ -z "$(find "$root" -maxdepth 1 -name '.vscode-tutor-work.*')" ]; then
  pass "管理下 work/ の再コピー失敗時は既存 work/ を保持し一時ディレクトリを残さない"
else
  fail "管理下 work/ の再コピー失敗時は既存 work/ を保持し一時ディレクトリを残さない"
fi

# ---------------------------------------------------------------------------

if [ "$failures" -gt 0 ]; then
  echo "$failures 件のテストが失敗しました。" >&2
  exit 1
fi
echo "すべてのテストに成功しました。"
