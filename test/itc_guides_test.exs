defmodule ITC.GuidesTest do
  use ExUnit.Case, async: true

  doctest_file("guides/interval_tree_clocks.md")
  doctest_file("guides/getting_started.md")
  doctest_file("guides/ownership.md")
  doctest_file("guides/causality.md")
  doctest_file("guides/wire_formats.md")
  doctest_file("guides/security.md")
  doctest_file("guides/interoperability.md")
  doctest_file("guides/performance.md")
  doctest_file("guides/examples.md")
end
