using System;
using System.IO;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class PatchDirectEnetPerformance
{
    private const string ProfileVariable = "ISTA_DIRECT_ENET_PERFORMANCE_PROFILE";

    private static MethodReference ImportGetEnvironmentVariable(ModuleDefinition module)
    {
        return module.ImportReference(typeof(Environment).GetMethod(
            "GetEnvironmentVariable",
            new[] { typeof(string) }));
    }

    private static MethodReference ImportStringEquality(ModuleDefinition module)
    {
        return module.ImportReference(typeof(string).GetMethod(
            "op_Equality",
            new[] { typeof(string), typeof(string) }));
    }

    private static int PatchEnetInitialization(ModuleDefinition module)
    {
        TypeDefinition type = module.GetType("BMW.Rheingold.VehicleCommunication.ECUKom");
        if (type == null)
            return 0;
        MethodDefinition method = type.Methods.SingleOrDefault(candidate =>
            candidate.Name == "InitializeEnetDevice" &&
            candidate.HasBody &&
            candidate.Parameters.Count == 1);
        if (method == null)
            return 0;

        Instruction isDoIpCall = method.Body.Instructions.Single(instruction =>
            instruction.OpCode == OpCodes.Callvirt &&
            instruction.Operand != null &&
            instruction.Operand.ToString().Contains("IVciDevice::get_IsDoIP"));
        Instruction isDoIpBranch = isDoIpCall.Next;
        if (isDoIpBranch == null ||
            (isDoIpBranch.OpCode != OpCodes.Brfalse && isDoIpBranch.OpCode != OpCodes.Brfalse_S) ||
            !(isDoIpBranch.Operand is Instruction tcpInitialization))
            throw new InvalidOperationException("unexpected InitializeEnetDevice IsDoIP branch");

        ILProcessor il = method.Body.GetILProcessor();
        Instruction originalFirst = method.Body.Instructions[0];
        il.InsertBefore(originalFirst, il.Create(OpCodes.Ldstr, ProfileVariable));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Call, ImportGetEnvironmentVariable(module)));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Ldstr, "1"));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Call, ImportStringEquality(module)));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Brtrue, tcpInitialization));
        return 1;
    }

    private static int PatchS29PublicKeySetup(ModuleDefinition module)
    {
        TypeDefinition type = module.GetType("BMW.Rheingold.VehicleCommunication.ECUKom");
        if (type == null)
            return 0;
        MethodDefinition method = type.Methods.SingleOrDefault(candidate =>
            candidate.Name == "CreateEdiabasPublicKeyIfNotExist" &&
            candidate.HasBody &&
            candidate.ReturnType.FullName == "System.Void" &&
            candidate.Parameters.Count == 1);
        if (method == null)
            return 0;

        ILProcessor il = method.Body.GetILProcessor();
        Instruction originalFirst = method.Body.Instructions[0];
        il.InsertBefore(originalFirst, il.Create(OpCodes.Ldstr, ProfileVariable));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Call, ImportGetEnvironmentVariable(module)));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Ldstr, "1"));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Call, ImportStringEquality(module)));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Brfalse, originalFirst));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Ret));
        return 1;
    }

    private static int PatchNvmDiscovery(ModuleDefinition module)
    {
        TypeDefinition type = module.GetType("BMW.Rheingold.xVM.VMUtils");
        if (type == null)
            return 0;
        MethodDefinition method = type.Methods.SingleOrDefault(candidate =>
            candidate.Name == "getDeviceInformation" &&
            candidate.IsStatic &&
            candidate.HasBody &&
            candidate.Parameters.Count == 2 &&
            candidate.Parameters[0].ParameterType.FullName == "System.String" &&
            candidate.Parameters[1].ParameterType.FullName == "System.Int32");
        if (method == null)
            return 0;

        ILProcessor il = method.Body.GetILProcessor();
        Instruction originalFirst = method.Body.Instructions[0];
        il.InsertBefore(originalFirst, il.Create(OpCodes.Ldstr, ProfileVariable));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Call, ImportGetEnvironmentVariable(module)));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Ldstr, "1"));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Call, ImportStringEquality(module)));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Brfalse, originalFirst));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Ldnull));
        il.InsertBefore(originalFirst, il.Create(OpCodes.Ret));
        return 1;
    }

    public static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("usage: patch-direct-enet-performance INPUT OUTPUT");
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
        int enetCount = PatchEnetInitialization(module);
        int s29Count = PatchS29PublicKeySetup(module);
        int nvmCount = PatchNvmDiscovery(module);
        bool vehicleCommunicationTarget = enetCount == 1 && s29Count == 1 && nvmCount == 0;
        bool nvmTarget = enetCount == 0 && s29Count == 0 && nvmCount == 1;
        if (!vehicleCommunicationTarget && !nvmTarget)
        {
            Console.Error.WriteLine(
                "unexpected direct-ENET performance targets; found ENET={0}, S29={1}, NVM={2}",
                enetCount,
                s29Count,
                nvmCount);
            return 1;
        }

        module.Write(args[1]);
        Console.WriteLine(
            "added opt-in direct-ENET performance profile to {0}",
            args[0]);
        return 0;
    }
}
