using System;
using System.IO;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;

// ISTA has already discovered whether a direct-ENET vehicle speaks HSFZ or
// DoIP, but does not tell EDIABAS. EDIABAS.INI lists both, so EDIABAS probes
// again before every connect and waits out the whole probe window, and it
// reconnects after each functional job. Name the protocol for vehicles that
// ISTA identified as HSFZ; DoIP, ICOM and PTT connections are unchanged.
internal static class PatchHsfzProtocol
{
    private const string TcpSettings =
        ";DiagnosticPort=6801;ControlPort=6811;Authentication=None;NetworkProtocol=TCP";
    private const string ProtocolSetting = ";VehicleProtocol=HSFZ";

    public static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("usage: patch-hsfz-protocol INPUT OUTPUT");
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
            .GetType("BMW.Rheingold.VehicleCommunication.ECUKom")
            .Methods.Single(candidate => candidate.Name == "InitializeEnetDevice" && candidate.HasBody);
        Instruction settings = method.Body.Instructions.Single(instruction =>
            instruction.OpCode == OpCodes.Ldstr && (string)instruction.Operand == TcpSettings);
        Instruction concat = settings.Next;
        Instruction initialize = concat.Next;
        if (concat.OpCode != OpCodes.Call ||
            ((MethodReference)concat.Operand).FullName !=
                "System.String System.String::Concat(System.String,System.String,System.String)" ||
            initialize.OpCode != OpCodes.Callvirt ||
            ((MethodReference)initialize.Operand).Name != "apiInitExt")
            throw new InvalidOperationException("unexpected InitializeEnetDevice TCP initialization");
        var isDoIp = (MethodReference)method.Body.Instructions.First(instruction =>
            instruction.OpCode == OpCodes.Callvirt &&
            ((MethodReference)instruction.Operand).Name == "get_IsDoIP").Operand;

        MethodReference append = module.ImportReference(typeof(string).GetMethod(
            "Concat",
            new[] { typeof(string), typeof(string) }));
        ILProcessor il = method.Body.GetILProcessor();
        il.InsertBefore(initialize, il.Create(OpCodes.Ldarg_1));
        il.InsertBefore(initialize, il.Create(OpCodes.Callvirt, isDoIp));
        il.InsertBefore(initialize, il.Create(OpCodes.Brtrue, initialize));
        il.InsertBefore(initialize, il.Create(OpCodes.Ldstr, ProtocolSetting));
        il.InsertBefore(initialize, il.Create(OpCodes.Call, append));

        module.Write(args[1]);
        Console.WriteLine("named the HSFZ vehicle protocol in {0}", args[0]);
        return 0;
    }
}
