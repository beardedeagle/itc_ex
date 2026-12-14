#!/usr/bin/env bash
set -euo pipefail

elixir=$(awk '$1 == "elixir" {print $2}' .tool-versions)
otp=$(awk '$1 == "erlang" {print $2}' .tool-versions)
[[ $elixir =~ ^[0-9]+\.[0-9]+\.[0-9]+-otp-[0-9]+$ ]]
[[ ${elixir##*-otp-} == "${otp%%.*}" ]]
export EXPECTED_ELIXIR=${ELIXIR_PIN:-${elixir%-otp-*}}
export EXPECTED_OTP=${OTP_PIN:-$otp}
[[ $EXPECTED_ELIXIR =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ $otp =~ ^[0-9]+(\.[0-9]+)+$ && $EXPECTED_OTP =~ ^[0-9]+(\.[0-9]+)+$ ]]

case "$1" in
  resolve)
    printf 'elixir=%s\notp=%s\n' "$EXPECTED_ELIXIR" "$EXPECTED_OTP"
    ;;
  check)
    elixir -e '
      file = Path.join([to_string(:code.root_dir()), "releases", System.otp_release(), "OTP_VERSION"])
      otp = String.trim(File.read!(file))
      IO.puts("Elixir #{System.version()} on Erlang/OTP #{otp}")
      true = System.version() == System.fetch_env!("EXPECTED_ELIXIR")
      true = otp == System.fetch_env!("EXPECTED_OTP")
    '
    ;;
  *) exit 1 ;;
esac
