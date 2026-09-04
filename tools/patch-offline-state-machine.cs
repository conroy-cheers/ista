using System;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class PatchOfflineStateMachine
{
    private const string StateMachineType =
        "BMW.ISPI.TRIC.ISTA.DiagnoseStateMachine.DiagnoseStateMachine";
    private const string SettingName = "BMW.Rheingold.OnlineMode";

    public static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("usage: patch-offline-state-machine INPUT OUTPUT");
            return 2;
        }

        ModuleDefinition module = ModuleDefinition.ReadModule(
            args[0],
            new ReaderParameters { InMemory = true, ReadSymbols = false });
        TypeDefinition stateMachine = module.GetType(StateMachineType);
        if (stateMachine == null)
        {
            Console.Error.WriteLine("diagnosis state-machine type was not found");
            return 1;
        }

        int patched = 0;
        foreach (MethodDefinition method in stateMachine.Methods)
        {
            if (method.Name != "CalculateKIS" || !method.HasBody)
                continue;

            for (int index = 0; index + 2 < method.Body.Instructions.Count; index++)
            {
                Instruction setting = method.Body.Instructions[index];
                Instruction defaultValue = method.Body.Instructions[index + 1];
                Instruction configLookup = method.Body.Instructions[index + 2];
                if (setting.OpCode != OpCodes.Ldstr ||
                    (string)setting.Operand != SettingName ||
                    defaultValue.OpCode != OpCodes.Ldc_I4_1 ||
                    configLookup.OpCode != OpCodes.Call ||
                    configLookup.Operand == null ||
                    configLookup.Operand.ToString().IndexOf(
                        "ConfigSettings::getConfigStringAsBoolean",
                        StringComparison.Ordinal) < 0)
                    continue;

                setting.OpCode = OpCodes.Nop;
                setting.Operand = null;
                defaultValue.OpCode = OpCodes.Ldc_I4_0;
                defaultValue.Operand = null;
                configLookup.OpCode = OpCodes.Nop;
                configLookup.Operand = null;
                patched++;
            }
        }

        if (patched != 1)
        {
            Console.Error.WriteLine(
                "expected exactly one online KIS branch, found {0}",
                patched);
            return 1;
        }

        module.Write(args[1]);
        Console.WriteLine("disabled online KIS branch in {0}", args[0]);
        return 0;
    }
}
