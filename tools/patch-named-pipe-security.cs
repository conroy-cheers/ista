using System;
using System.Collections.Generic;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class PatchNamedPipeSecurity
{
    private static IEnumerable<TypeDefinition> WalkTypes(IEnumerable<TypeDefinition> types)
    {
        foreach (TypeDefinition type in types)
        {
            yield return type;
            foreach (TypeDefinition nested in WalkTypes(type.NestedTypes))
                yield return nested;
        }
    }

    public static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("usage: patch-named-pipe-security INPUT OUTPUT");
            return 2;
        }

        ModuleDefinition module = ModuleDefinition.ReadModule(
            args[0],
            new ReaderParameters { InMemory = true, ReadSymbols = false });
        int patched = 0;

        foreach (TypeDefinition type in WalkTypes(module.Types))
        {
            foreach (MethodDefinition method in type.Methods)
            {
                if (!method.HasBody)
                    continue;

                ILProcessor il = method.Body.GetILProcessor();
                foreach (Instruction instruction in
                    new List<Instruction>(method.Body.Instructions))
                {
                    MethodReference constructor = instruction.Operand as MethodReference;
                    if (instruction.OpCode != OpCodes.Newobj ||
                        constructor == null ||
                        constructor.Name != ".ctor" ||
                        constructor.Parameters.Count != 0 ||
                        constructor.DeclaringType.FullName !=
                            "System.ServiceModel.NetNamedPipeBinding")
                        continue;

                    TypeReference securityMode = new TypeReference(
                        "System.ServiceModel",
                        "NetNamedPipeSecurityMode",
                        module,
                        constructor.DeclaringType.Scope,
                        true);
                    MethodReference replacement = new MethodReference(
                        ".ctor",
                        module.TypeSystem.Void,
                        constructor.DeclaringType)
                    {
                        HasThis = true,
                        ExplicitThis = false,
                        CallingConvention = MethodCallingConvention.Default
                    };
                    replacement.Parameters.Add(new ParameterDefinition(securityMode));

                    il.InsertBefore(instruction, il.Create(OpCodes.Ldc_I4_0));
                    instruction.Operand = module.ImportReference(replacement);
                    patched++;
                }
            }
        }

        if (patched == 0)
        {
            Console.Error.WriteLine("no parameterless NetNamedPipeBinding constructors found");
            return 1;
        }

        module.Write(args[1]);
        Console.WriteLine("patched {0} constructor(s) in {1}", patched, args[0]);
        return 0;
    }
}
