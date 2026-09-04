using System;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class PatchOfflineVinValidation
{
    private const string VehicleIdentType = "BMW.Rheingold.Diagnostics.VehicleIdent";
    private const string SettingName =
        "BMW.Rheingold.Diagnostics.VehicleIdent.VehicleVINValidation.Enabled";

    public static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("usage: patch-offline-vin-validation INPUT OUTPUT");
            return 2;
        }

        ModuleDefinition module = ModuleDefinition.ReadModule(
            args[0],
            new ReaderParameters { InMemory = true, ReadSymbols = false });
        TypeDefinition vehicleIdent = module.GetType(VehicleIdentType);
        if (vehicleIdent == null)
        {
            Console.Error.WriteLine("VehicleIdent type was not found");
            return 1;
        }

        int vinDefaultsPatched = 0;
        int onlineKisMethodsPatched = 0;
        foreach (MethodDefinition method in vehicleIdent.Methods)
        {
            if (!method.HasBody)
                continue;

            if (method.Name == "CalculatedEcusWithKIS")
            {
                method.Body.Instructions.Clear();
                method.Body.ExceptionHandlers.Clear();
                method.Body.Variables.Clear();
                method.Body.InitLocals = false;
                ILProcessor il = method.Body.GetILProcessor();
                il.Append(il.Create(OpCodes.Ldc_I4_0));
                il.Append(il.Create(OpCodes.Ret));
                onlineKisMethodsPatched++;
                continue;
            }

            if (method.Name != "GetVin17")
                continue;

            for (int index = 0; index + 1 < method.Body.Instructions.Count; index++)
            {
                Instruction setting = method.Body.Instructions[index];
                Instruction defaultValue = method.Body.Instructions[index + 1];
                if (setting.OpCode != OpCodes.Ldstr ||
                    (string)setting.Operand != SettingName ||
                    defaultValue.OpCode != OpCodes.Ldc_I4_1)
                    continue;

                defaultValue.OpCode = OpCodes.Ldc_I4_0;
                defaultValue.Operand = null;
                vinDefaultsPatched++;
            }
        }

        if (vinDefaultsPatched != 1 || onlineKisMethodsPatched != 1)
        {
            Console.Error.WriteLine(
                "expected one VIN default and one online KIS method, found VIN={0}, KIS={1}",
                vinDefaultsPatched,
                onlineKisMethodsPatched);
            return 1;
        }

        module.Write(args[1]);
        Console.WriteLine("patched offline VIN validation and KIS handling in {0}", args[0]);
        return 0;
    }
}
