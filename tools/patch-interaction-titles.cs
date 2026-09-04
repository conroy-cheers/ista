using System;
using System.IO;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class PatchInteractionTitles
{
    private const string InteractionModelType =
        "BMW.Rheingold.CoreFramework.Interaction.Models.InteractionModel";
    private const string PatcherMarker = "ISTA-Patcher";
    private static readonly string NullPadding = " " + new string('\0', 39);

    public static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("usage: patch-interaction-titles INPUT OUTPUT");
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
        TypeDefinition interactionModel = module.GetType(InteractionModelType);
        FieldDefinition titleField = interactionModel == null
            ? null
            : interactionModel.Fields.SingleOrDefault(field =>
                field.Name == "title" &&
                field.FieldType.FullName == "System.String");
        PropertyDefinition titleProperty = interactionModel == null
            ? null
            : interactionModel.Properties.SingleOrDefault(property =>
                property.Name == "Title" &&
                property.PropertyType.FullName == "System.String");
        MethodDefinition getter = titleProperty == null ? null : titleProperty.GetMethod;

        if (interactionModel == null ||
            titleField == null ||
            getter == null ||
            !getter.HasBody ||
            getter.IsStatic ||
            getter.Parameters.Count != 0 ||
            getter.ReturnType.FullName != "System.String")
        {
            Console.Error.WriteLine("expected InteractionModel.Title getter was not found");
            return 1;
        }

        int markerCount = getter.Body.Instructions.Count(instruction =>
            instruction.OpCode == OpCodes.Ldstr &&
            string.Equals(instruction.Operand as string, PatcherMarker, StringComparison.Ordinal));
        int paddingCount = getter.Body.Instructions.Count(instruction =>
            instruction.OpCode == OpCodes.Ldstr &&
            string.Equals(instruction.Operand as string, NullPadding, StringComparison.Ordinal));
        int titleLoadCount = getter.Body.Instructions.Count(instruction =>
            instruction.OpCode == OpCodes.Ldfld &&
            instruction.Operand is FieldReference field &&
            field.FullName == titleField.FullName);

        if (markerCount != 1 || paddingCount != 1 || titleLoadCount != 4)
        {
            Console.Error.WriteLine(
                "unexpected InteractionModel.Title getter; found marker={0}, padding={1}, title-loads={2}",
                markerCount,
                paddingCount,
                titleLoadCount);
            return 1;
        }

        getter.Body.Instructions.Clear();
        getter.Body.ExceptionHandlers.Clear();
        getter.Body.Variables.Clear();
        getter.Body.InitLocals = false;
        ILProcessor il = getter.Body.GetILProcessor();
        il.Append(il.Create(OpCodes.Ldarg_0));
        il.Append(il.Create(OpCodes.Ldfld, titleField));
        il.Append(il.Create(OpCodes.Ret));

        module.Write(args[1]);
        Console.WriteLine("removed NUL padding from InteractionModel.Title in {0}", args[0]);
        return 0;
    }
}
