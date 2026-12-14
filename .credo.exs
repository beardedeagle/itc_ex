%{
  configs: [
    %{
      name: "default",
      files: %{
        included: [
          "lib/",
          "test/",
          "bench/",
          "scripts/",
          "mix.exs",
          ".formatter.exs",
          ".credo.exs"
        ]
      },
      strict: true
    }
  ]
}
