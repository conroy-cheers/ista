using System;
using System.IO;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class PatchResizableWindow
{
    private const string MainWindowType = "BMW.Rheingold.ISTAGUI.MainWindow";
    private const double RelaxedMinWidth = 400.0;
    private const double RelaxedMinHeight = 300.0;
    private const int ResizeModeCanResize = 2; // System.Windows.ResizeMode.CanResize

    public static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("usage: patch-resizable-window INPUT OUTPUT");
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

        TypeDefinition mainWindow = module.GetType(MainWindowType);
        MethodDefinition ctor = mainWindow == null
            ? null
            : mainWindow.Methods.SingleOrDefault(method =>
                method.IsConstructor &&
                !method.IsStatic &&
                method.HasBody &&
                method.Parameters.Count == 1);

        if (mainWindow == null || ctor == null)
        {
            Console.Error.WriteLine("expected MainWindow(IMainWindowViewModel) constructor was not found");
            return 1;
        }

        AssemblyNameReference presentationFramework = module.AssemblyReferences.SingleOrDefault(
            reference => reference.Name == "PresentationFramework");
        if (presentationFramework == null)
        {
            Console.Error.WriteLine("expected PresentationFramework assembly reference was not found");
            return 1;
        }

        Instruction initCall = ctor.Body.Instructions.SingleOrDefault(instruction =>
            instruction.OpCode == OpCodes.Call &&
            instruction.Operand is MethodReference method &&
            method.DeclaringType.FullName == MainWindowType &&
            method.Name == "InitializeComponent" &&
            method.Parameters.Count == 0);

        MethodReference setMinWidth = ctor.Body.Instructions
            .Where(instruction =>
                instruction.OpCode == OpCodes.Call &&
                instruction.Operand is MethodReference method &&
                method.DeclaringType.FullName == "System.Windows.FrameworkElement" &&
                method.Name == "set_MinWidth")
            .Select(instruction => (MethodReference)instruction.Operand)
            .SingleOrDefault();

        MethodReference setMinHeight = ctor.Body.Instructions
            .Where(instruction =>
                instruction.OpCode == OpCodes.Call &&
                instruction.Operand is MethodReference method &&
                method.DeclaringType.FullName == "System.Windows.FrameworkElement" &&
                method.Name == "set_MinHeight")
            .Select(instruction => (MethodReference)instruction.Operand)
            .SingleOrDefault();

        if (initCall == null || setMinWidth == null || setMinHeight == null)
        {
            Console.Error.WriteLine("unexpected MainWindow constructor shape; missing InitializeComponent/MinWidth/MinHeight");
            return 1;
        }

        var windowType = new TypeReference("System.Windows", "Window", module, presentationFramework);
        var resizeModeType = new TypeReference("System.Windows", "ResizeMode", module, presentationFramework)
        {
            IsValueType = true,
        };
        var setResizeMode = new MethodReference("set_ResizeMode", module.TypeSystem.Void, windowType)
        {
            HasThis = true,
        };
        setResizeMode.Parameters.Add(new ParameterDefinition(resizeModeType));

        // Insert right after InitializeComponent() so it overrides
        // Window.ResizeMode="NoResize" loaded from MainWindow.xaml while
        // keeping the initial 1024x823 Width/Height intact.
        ILProcessor il = ctor.Body.GetILProcessor();
        Instruction anchor = initCall;

        anchor = InsertAfter(il, anchor, il.Create(OpCodes.Ldarg_0));
        anchor = InsertAfter(il, anchor, il.Create(OpCodes.Ldc_I4, ResizeModeCanResize));
        anchor = InsertAfter(il, anchor, il.Create(OpCodes.Call, setResizeMode));

        anchor = InsertAfter(il, anchor, il.Create(OpCodes.Ldarg_0));
        anchor = InsertAfter(il, anchor, il.Create(OpCodes.Ldc_R8, RelaxedMinWidth));
        anchor = InsertAfter(il, anchor, il.Create(OpCodes.Call, setMinWidth));

        anchor = InsertAfter(il, anchor, il.Create(OpCodes.Ldarg_0));
        anchor = InsertAfter(il, anchor, il.Create(OpCodes.Ldc_R8, RelaxedMinHeight));
        anchor = InsertAfter(il, anchor, il.Create(OpCodes.Call, setMinHeight));

        // Expand short branches if inserting instructions pushed any target
        // beyond sbyte range.
        foreach (Instruction instruction in ctor.Body.Instructions)
        {
            if (instruction.OpCode == OpCodes.Br_S) instruction.OpCode = OpCodes.Br;
            else if (instruction.OpCode == OpCodes.Brfalse_S) instruction.OpCode = OpCodes.Brfalse;
            else if (instruction.OpCode == OpCodes.Brtrue_S) instruction.OpCode = OpCodes.Brtrue;
            else if (instruction.OpCode == OpCodes.Beq_S) instruction.OpCode = OpCodes.Beq;
            else if (instruction.OpCode == OpCodes.Bge_S) instruction.OpCode = OpCodes.Bge;
            else if (instruction.OpCode == OpCodes.Bgt_S) instruction.OpCode = OpCodes.Bgt;
            else if (instruction.OpCode == OpCodes.Ble_S) instruction.OpCode = OpCodes.Ble;
            else if (instruction.OpCode == OpCodes.Blt_S) instruction.OpCode = OpCodes.Blt;
            else if (instruction.OpCode == OpCodes.Bne_Un_S) instruction.OpCode = OpCodes.Bne_Un;
            else if (instruction.OpCode == OpCodes.Bge_Un_S) instruction.OpCode = OpCodes.Bge_Un;
            else if (instruction.OpCode == OpCodes.Bgt_Un_S) instruction.OpCode = OpCodes.Bgt_Un;
            else if (instruction.OpCode == OpCodes.Ble_Un_S) instruction.OpCode = OpCodes.Ble_Un;
            else if (instruction.OpCode == OpCodes.Blt_Un_S) instruction.OpCode = OpCodes.Blt_Un;
            else if (instruction.OpCode == OpCodes.Leave_S) instruction.OpCode = OpCodes.Leave;
        }

        module.Write(args[1]);
        Console.WriteLine(
            "enabled ResizeMode.CanResize (min {0}x{1}) on MainWindow in {2}",
            RelaxedMinWidth,
            RelaxedMinHeight,
            args[0]);
        return 0;
    }

    private static Instruction InsertAfter(ILProcessor il, Instruction anchor, Instruction next)
    {
        il.InsertAfter(anchor, next);
        return next;
    }
}
