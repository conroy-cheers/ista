using System;
using System.Collections.Generic;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class PatchDiagnosticOnlyDefaults
{
    private static readonly HashSet<string> DisabledSettings = new HashSet<string>
    {
        "BMW.Rheingold.CoreFramework.Start.EarlyZgwRepair",
        "BMW.Rheingold.Programming.PsdzService.EarlyStart",
    };

    private static IEnumerable<TypeDefinition> AllTypes(IEnumerable<TypeDefinition> roots)
    {
        foreach (TypeDefinition type in roots)
        {
            yield return type;
            foreach (TypeDefinition nested in AllTypes(type.NestedTypes))
                yield return nested;
        }
    }

    public static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("usage: patch-diagnostic-only-defaults INPUT OUTPUT");
            return 2;
        }

        ModuleDefinition module = ModuleDefinition.ReadModule(
            args[0],
            new ReaderParameters { InMemory = true, ReadSymbols = false });

        var patchCounts = new Dictionary<string, int>();
        foreach (string settingName in DisabledSettings)
            patchCounts[settingName] = 0;
        foreach (TypeDefinition type in AllTypes(module.Types))
        foreach (MethodDefinition method in type.Methods)
        {
            if (!method.HasBody)
                continue;

            for (int index = 0; index + 2 < method.Body.Instructions.Count; index++)
            {
                Instruction setting = method.Body.Instructions[index];
                Instruction defaultValue = method.Body.Instructions[index + 1];
                Instruction configLookup = method.Body.Instructions[index + 2];
                string settingName = setting.Operand as string;
                if (setting.OpCode != OpCodes.Ldstr ||
                    settingName == null ||
                    !DisabledSettings.Contains(settingName) ||
                    defaultValue.OpCode != OpCodes.Ldc_I4_1 ||
                    configLookup.OpCode != OpCodes.Call ||
                    configLookup.Operand == null ||
                    configLookup.Operand.ToString().IndexOf(
                        "ConfigSettings::getConfigStringAsBoolean",
                        StringComparison.Ordinal) < 0)
                    continue;

                // This package intentionally contains no PSdZ programming
                // data. Replace the whole setting lookup with a constant false
                // so a vendor configuration value cannot re-enable an early
                // programming-only path and deadlock diagnostic startup.
                setting.OpCode = OpCodes.Nop;
                setting.Operand = null;
                defaultValue.OpCode = OpCodes.Ldc_I4_0;
                defaultValue.Operand = null;
                configLookup.OpCode = OpCodes.Nop;
                configLookup.Operand = null;
                patchCounts[settingName]++;
                Console.WriteLine(
                    "disabled {0} lookup in {1}::{2}",
                    settingName,
                    type.FullName,
                    method.Name);
            }
        }

        int diagnosticOnlyProgrammingInitializers = 0;
        foreach (TypeDefinition type in AllTypes(module.Types))
        foreach (MethodDefinition method in type.Methods)
        {
            if (!method.HasBody ||
                type.FullName != "BMW.Rheingold.RheingoldSessionController.Logic" ||
                method.Name != "InitProgrammingSession" ||
                method.ReturnType.FullName != "System.Boolean" ||
                method.Parameters.Count != 4 ||
                method.Parameters[3].Name != "avoidPsdzInitialization" ||
                method.Parameters[3].ParameterType.FullName != "System.Boolean")
                continue;

            // The vendor method always constructs a temporary programming
            // session before a diagnostic vehicle test. Even its nominal
            // avoidPsdzInitialization path ultimately starts the PSdZ Java
            // service, which cannot become ready without the deliberately
            // omitted programming data. The session already owns initialized
            // ProgrammingSessionData from Logic's constructor, so report the
            // optional pre-test initialization as complete without entering
            // the programming subsystem.
            ILProcessor il = method.Body.GetILProcessor();
            method.Body.Instructions.Clear();
            method.Body.ExceptionHandlers.Clear();
            method.Body.Variables.Clear();
            method.Body.InitLocals = false;
            il.Append(il.Create(OpCodes.Ldc_I4_1));
            il.Append(il.Create(OpCodes.Ret));
            diagnosticOnlyProgrammingInitializers++;
            Console.WriteLine(
                "forced diagnostic-only programming initialization in {0}::{1}",
                type.FullName,
                method.Name);
        }

        bool countsAreExact = true;
        foreach (string settingName in DisabledSettings)
            countsAreExact &= patchCounts[settingName] == 2;
        if (!countsAreExact || diagnosticOnlyProgrammingInitializers != 1)
        {
            Console.Error.WriteLine(
                "expected two defaults for each diagnostic-only setting and one programming initializer; found EarlyZgwRepair={0}, PsdzService.EarlyStart={1}, InitProgrammingSession={2}",
                patchCounts["BMW.Rheingold.CoreFramework.Start.EarlyZgwRepair"],
                patchCounts["BMW.Rheingold.Programming.PsdzService.EarlyStart"],
                diagnosticOnlyProgrammingInitializers);
            return 1;
        }

        module.Write(args[1]);
        return 0;
    }
}
