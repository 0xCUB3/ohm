using OhmKernel.Contracts;

namespace OhmKernel.Generator;

/// Generates the contract codecs and models from the C# contract records.
///
/// `dotnet run --project OhmKernel/tools/OhmKernel.Generator [-- --check] [--root PATH] [--catalog PATH]`
/// writes the C# codec, the two Swift files, the C tag header, the C++
/// engine codec and the desktop interface's TypeScript models and codec. The
/// Swift files hold only what the Swift sources use. With `--check` it writes nothing and fails when any output is
/// stale. Either way it fails when a Swift source other than its own calls a
/// wire initializer, or when a view source reads a read-model object's whole
/// record.
internal static class Program {
    #region Variables

    private const string CheckOption = "--check";
    private const string RootOption = "--root";
    private const string CatalogOption = "--catalog";
    private const string SwiftContracts = "OhmShared/Infrastructure/Core/Generated/CoreContracts.generated.swift";
    private const string SwiftCodec = "OhmShared/Infrastructure/Core/Generated/CoreCodec.generated.swift";

    #endregion

    #region Actions - Generation

    public static int Main(string[] args) {
        bool check = args.Contains(CheckOption);
        try {
            string root = RepositoryRoot(args);
            var catalog = StringCatalog.Load(CatalogPath(args, root));
            var schema = ContractSchema.Load(typeof(Intent).Assembly);
            var sources = SwiftSources(root).ToList();
            var use = SwiftUse.Of(schema, sources);
            var outputs = new Dictionary<string, string> {
                ["OhmKernel/src/OhmKernel.Native/Generated/ContractCodec.g.cs"] = CSharpCodecEmitter.Emit(schema),
                [SwiftContracts] = SwiftEmitter.EmitContracts(schema, use),
                [SwiftCodec] = SwiftEmitter.EmitCodec(schema, use),
                ["OhmContracts/include/ohm_contracts.h"] = CHeaderEmitter.Emit(schema),
                ["OhmContracts/include/ohm_engine_contract.h"] = CppCodecEmitter.Emit(schema.Engine),
                ["OhmDesktop/ui/packages/contracts/src/contracts.generated.ts"] = TypeScriptEmitter.Emit(schema, catalog)
            };
            int result = check ? Check(root, outputs) : Write(root, outputs);
            var misuses = SwiftEmitter.WireInitializerCalls(schema, sources).Concat(SwiftEmitter.WholeRecordReads(schema, sources)).ToList();
            foreach (var misuse in misuses) Console.Error.WriteLine($"error: {misuse}");
            return misuses.Count == 0 ? result : 1;
        } catch (ContractSchemaException error) {
            Console.Error.WriteLine($"error: {error.Message}");
            return 2;
        }
    }

    private static int Write(string root, Dictionary<string, string> outputs) {
        foreach (var (path, text) in outputs) {
            string file = Path.Combine(root, path);
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            if (File.Exists(file) && File.ReadAllText(file) == text) continue;
            File.WriteAllText(file, text);
            Console.WriteLine($"Generated {path}");
        }
        Console.WriteLine("Contract sources are current.");
        return 0;
    }

    private static int Check(string root, Dictionary<string, string> outputs) {
        var stale = outputs.Where(output => {
            string file = Path.Combine(root, output.Key);
            return !File.Exists(file) || File.ReadAllText(file) != output.Value;
        }).Select(output => output.Key).ToList();
        foreach (var path in stale) Console.Error.WriteLine($"error: {path} is stale. Run Scripts/control-plane/generate-contracts.sh.");
        if (stale.Count == 0) Console.WriteLine("Contract sources are current.");
        return stale.Count == 0 ? 0 : 1;
    }

    /// Every Swift source under the root except the generator's own outputs,
    /// by its path from the root. Hidden directories, such as `.git` and
    /// `.build`, and linked ones are skipped.
    private static IEnumerable<(string Path, string Text)> SwiftSources(string root) {
        var options = new EnumerationOptions {
            RecurseSubdirectories = true,
            AttributesToSkip = FileAttributes.Hidden | FileAttributes.System | FileAttributes.ReparsePoint
        };
        return Directory.EnumerateFiles(root, "*.swift", options)
            .Select(file => Path.GetRelativePath(root, file).Replace(Path.DirectorySeparatorChar, '/'))
            .Where(path => path is not (SwiftContracts or SwiftCodec))
            .Order(StringComparer.Ordinal)
            .Select(path => (path, File.ReadAllText(Path.Combine(root, path))));
    }

    /// The `--root` argument, or the nearest directory above the working
    /// directory that holds `OhmContracts/include`.
    private static string RepositoryRoot(string[] args) {
        int index = Array.IndexOf(args, RootOption);
        if (index >= 0 && index + 1 < args.Length) return Path.GetFullPath(args[index + 1]);
        for (var directory = new DirectoryInfo(Environment.CurrentDirectory); directory is not null; directory = directory.Parent)
            if (Directory.Exists(Path.Combine(directory.FullName, "OhmContracts", "include"))) return directory.FullName;
        throw new ContractSchemaException("Cannot find the repository root; pass --root.");
    }

    /// The `--catalog` argument, or the repository's `Localizable.xcstrings`.
    private static string CatalogPath(string[] args, string root) {
        int index = Array.IndexOf(args, CatalogOption);
        if (index < 0) return Path.Combine(root, "OhmShared", "Resources", "Localizable.xcstrings");
        if (index + 1 >= args.Length) throw new ContractSchemaException("Missing path after --catalog.");
        return Path.GetFullPath(args[index + 1]);
    }

    #endregion
}
