# This project ships no runtime dependencies. Review new sources and licenses
# before trusting them in the development and test environments.
allowed = ~w(Apache-2.0 BSD-2-Clause MIT)
lock = Mix.Dep.Lock.read()

# Path dependencies can be absent from mix.lock.
Enum.each(Mix.Project.config()[:deps], fn
  {app, _version, opts} ->
    if :prod in List.wrap(Keyword.get(opts, :only, :prod)) do
      Mix.raise("The library must remain dependency-free in production")
    end

    if Keyword.has_key?(opts, :path) or not Map.has_key?(lock, app) do
      Mix.raise("Expected a locked Hex dependency for #{app}")
    end

  _ ->
    Mix.raise("Expected a versioned dependency limited to development or tests")
end)

for {app, spec} <- lock do
  case spec do
    {:hex, ^app, version, _, _, _, "hexpm", _} ->
      path = Path.join([Mix.Project.deps_path(), Atom.to_string(app), "hex_metadata.config"])
      {:ok, metadata} = :file.consult(String.to_charlist(path))
      metadata = Map.new(metadata)

      unless metadata["name"] == Atom.to_string(app) and metadata["version"] == version and
               match?([_ | _], metadata["licenses"]) and
               Enum.all?(metadata["licenses"], &(&1 in allowed)) do
        Mix.raise("Review dependency metadata and licenses for #{app}")
      end

    _ ->
      Mix.raise("Unapproved dependency source for #{app}")
  end
end
