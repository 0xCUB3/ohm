#!/bin/zsh
set -euo pipefail

repository_root="${0:A:h:h:h}"
cd "$repository_root/OhmKernel"

project="tests/OhmKernel.Tests/OhmKernel.Tests.csproj"
generator="tools/OhmKernel.Generator/OhmKernel.Generator.csproj"
dotnet restore "$project" --nologo
dotnet restore "$generator" --nologo

for project in src/OhmKernel/OhmKernel.csproj src/OhmKernel.Native/OhmKernel.Native.csproj "$generator" "$project"; do
  dotnet format analyzers "$project" --verify-no-changes --no-restore --verbosity quiet
  dotnet format style "$project" --verify-no-changes --no-restore --verbosity quiet
  dotnet format whitespace "$project" --verify-no-changes --no-restore --verbosity quiet
done

"$repository_root/Scripts/control-plane/generate-contracts.sh" --check
