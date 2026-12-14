defmodule ITC.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/beardedeagle/itc_ex"

  def project do
    [
      # The Erlang ITC packages on Hex already use :itc.
      app: :itc_ex,
      version: @version,
      elixir: "~> 1.17",
      # Mix doesn't enforce this when another project depends on itc_ex.
      elixirc_options: [warnings_as_errors: true],
      elixirc_paths: elixirc_paths(Mix.env()),
      test_coverage: [ignore_modules: [ITC.Spec, ITC.Generators], summary: [threshold: 0]],
      test_ignore_filters: [~r"/test_helper\.exs$", ~r"/fixtures/"],
      aliases: aliases(),
      deps: deps(),
      description: "Interval Tree Clocks: causality tracking for dynamic systems.",
      package: package(),
      docs: docs(),
      source_url: @source_url,
      dialyzer: [
        # Dialyzer can't prove that sums in recursive trees stay non-negative.
        # :missing_return and :underspecs would flag the widened types.
        flags: [:error_handling, :extra_return, :unmatched_returns]
      ]
    ]
  end

  def application, do: [extra_applications: []]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp aliases do
    [
      docs: &generate_docs/1,
      "ci.check": ["cmd just check"],
      precommit: ["cmd just ci-elixir"]
    ]
  end

  @mermaid "12.4.1"
  @diagram_cache "_build/mermaid-#{@mermaid}"
  @assets [
    {"dist/mermaid.min.js", "9b5293fd4b93ee841010d1089147c585d2a29a7f9605070d2a0d8d3c32f90820"},
    {"LICENSE", "ec9fb67dcb25eccc416ed56e1aab819222c805a2a4bfe4cb19e7556bf2ffde80"}
  ]

  # ExDoc copies shared assets into EPUBs too. Only HTML needs the renderer.
  defp generate_docs(args) do
    pages = Mix.Task.run("docs", args)

    for page <- pages, Path.extname(page) == ".html" do
      assets = Path.join(Path.dirname(page), "assets")
      destination = Path.join(assets, "mermaid")
      File.mkdir_p!(destination)
      File.cp!("guides/assets/diagrams.js", Path.join(assets, "diagrams.js"))
      File.mkdir_p!(@diagram_cache)

      for {name, digest} <- @assets do
        bytes = verified_asset!(name, digest)
        File.write!(Path.join(destination, Path.basename(name)), bytes)
      end
    end

    pages
  end

  defp verified_asset!(name, expected) do
    path = Path.join(@diagram_cache, Path.basename(name))
    cached? = File.regular?(path)
    bytes = if cached?, do: File.read!(path), else: fetch_asset!(name)

    unless Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == expected do
      Mix.raise("Mermaid #{name} failed its SHA-256 check")
    end

    unless cached?, do: File.write!(path, bytes, [:exclusive])
    bytes
  end

  defp fetch_asset!(name) do
    url = "https://cdn.jsdelivr.net/npm/mermaid@#{@mermaid}/#{name}"

    case System.cmd("curl", ["-q", "-fsS", "--retry", "3", "--max-time", "60", url]) do
      {bytes, 0} -> bytes
      {_, status} -> Mix.raise("Failed to fetch Mermaid #{name} (curl exit #{status})")
    end
  end

  defp deps do
    [
      {:stream_data, "~> 1.4", only: :test},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: :dev, runtime: false},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false}
    ]
  end

  defp package do
    [
      name: "itc_ex",
      licenses: ["Apache-2.0"],
      files: ~w(lib guides mix.exs README.md DISTRIBUTION.md CHANGELOG.md LICENSE .formatter.exs),
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/v#{@version}/CHANGELOG.md",
        "Paper" => "https://gsd.di.uminho.pt/members/cbm/ps/itc2008.pdf"
      }
    ]
  end

  defp docs do
    [
      main: "ITC",
      before_closing_body_tag: %{html: ~s(<script defer src="assets/diagrams.js"></script>)},
      extras: ~w(
        README.md
        guides/interval_tree_clocks.md
        guides/getting_started.md
        guides/ownership.md
        guides/causality.md
        guides/wire_formats.md
        guides/security.md
        guides/interoperability.md
        guides/performance.md
        guides/examples.md
        DISTRIBUTION.md
        CHANGELOG.md
      ),
      source_ref: "v#{@version}",
      groups_for_modules: ["Tree Algebra": [ITC.Id, ITC.Event]]
    ]
  end
end
