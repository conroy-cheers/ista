using System;
using System.IO;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;

// ISTA validates a VIN by looking up the 7-character VIN alone:
//
//   WHERE (@vin BETWEEN VINBANDFROM AND VINBANDTO)
//
// No index can bound that from both sides, so SQLite reads every range that
// starts below the VIN, out of 15 million. If both ends of a matching range
// share their first three characters, the VIN shares them too and the range
// starts at or after that prefix. So every match either starts in
// [prefix, vin] or is one of the few ranges that cross a prefix, for which
// tools/diagdoc-indexes.sql adds a partial index. The original condition is
// kept (the unary + only hides it from the index planner), so the result is
// the same set of rows for any data, with or without that index.
internal static class PatchVinRangeQuery
{
    private const string Original = "WHERE (@vin BETWEEN VINBANDFROM AND VINBANDTO)";
    private const string Bounded =
        "WHERE (@vin BETWEEN +VINBANDFROM AND +VINBANDTO) AND (" +
        "(VINBANDFROM >= substr(@vin, 1, 3) AND VINBANDFROM <= @vin) OR " +
        "(substr(VINBANDFROM, 1, 3) <> substr(VINBANDTO, 1, 3) AND VINBANDFROM <= @vin))";

    public static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("usage: patch-vin-range-query INPUT OUTPUT");
            return 2;
        }

        var resolver = new DefaultAssemblyResolver();
        resolver.AddSearchDirectory(Path.GetDirectoryName(Path.GetFullPath(args[0])));
        ModuleDefinition module = ModuleDefinition.ReadModule(
            args[0],
            new ReaderParameters
            {
                InMemory = true,
                ReadSymbols = false,
                AssemblyResolver = resolver,
            });

        MethodDefinition method = module
            .GetType("BMW.Rheingold.Data.ConWoyConnector.ConWoyDataProviderSQLite")
            .Methods.Single(candidate =>
                candidate.Name == "GetMatchingVinrangesFromWSI" && candidate.HasBody);
        Instruction query = method.Body.Instructions.Single(instruction =>
            instruction.OpCode == OpCodes.Ldstr &&
            ((string)instruction.Operand).EndsWith(Original, StringComparison.Ordinal));
        query.Operand = ((string)query.Operand).Replace(Original, Bounded);

        module.Write(args[1]);
        Console.WriteLine("bounded the VIN range lookup in {0}", args[0]);
        return 0;
    }
}
