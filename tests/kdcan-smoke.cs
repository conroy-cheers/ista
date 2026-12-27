using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

// Drives the packaged EdiabasLib exactly as ISTA's apiNET464 wrapper does:
// a plain __apiInit on api64.dll found through PATH.
internal static class KdcanSmoke
{
    private const string IstaRoot = @"C:\Program Files\BMW\ISPI\TRIC\ISTA";

    [DllImport("api64.dll", CharSet = CharSet.Ansi)]
    private static extern bool __apiInit(out uint handle);
    [DllImport("api64.dll", CharSet = CharSet.Ansi)]
    private static extern void __apiEnd(uint handle);
    [DllImport("api64.dll", CharSet = CharSet.Ansi)]
    private static extern bool __apiSetConfig(uint handle, string name, string value);
    [DllImport("api64.dll", CharSet = CharSet.Ansi)]
    private static extern bool __apiGetConfig(uint handle, string name, byte[] value);
    [DllImport("api64.dll", CharSet = CharSet.Ansi)]
    private static extern void __apiJob(uint handle, string ecu, string job, string para, string result);
    [DllImport("api64.dll", CharSet = CharSet.Ansi)]
    private static extern int __apiState(uint handle);
    [DllImport("api64.dll", CharSet = CharSet.Ansi)]
    private static extern int __apiErrorCode(uint handle);
    [DllImport("api64.dll", CharSet = CharSet.Ansi)]
    private static extern void __apiErrorText(uint handle, byte[] text, int length);
    [DllImport("api64.dll", CharSet = CharSet.Ansi)]
    private static extern bool __apiResultText(uint handle, byte[] text, string name, ushort set, string format);

    private static StreamWriter output;

    private static string Text(byte[] buffer)
    {
        int end = Array.IndexOf(buffer, (byte)0);
        return Encoding.ASCII.GetString(buffer, 0, end < 0 ? buffer.Length : end);
    }

    private static string Config(uint handle, string name)
    {
        var buffer = new byte[1024];
        return __apiGetConfig(handle, name, buffer) ? Text(buffer) : "<unavailable>";
    }

    public static int Main(string[] args)
    {
        using (output = new StreamWriter(@"C:\kdcan-smoke\result.txt") { AutoFlush = true })
        {
            try
            {
                // Follow ISTA's own configured path rather than assuming one.
                string release = IstaRoot + @"\TesterGui\bin\Release";
                var config = new System.Xml.XmlDocument();
                config.Load(release + @"\ISTAGUI.exe.config");
                string relative = config.SelectSingleNode(
                    "/configuration/appSettings/add[@key='BMW.Rheingold.ISTAGUI.BinPathModifications']/@value").Value;
                string bin = Path.GetFullPath(Path.Combine(release, relative));
                Environment.SetEnvironmentVariable("PATH", bin + ";" + Environment.GetEnvironmentVariable("PATH"));
                output.WriteLine("bin=" + bin);

                // EdiabasLib reports every open failure as IFH-0018; keep the cause.
                try
                {
                    for (int cycle = 0; cycle < 5; cycle++)
                    {
                        using (var port = new System.IO.Ports.SerialPort("COM3", 9600))
                        {
                            port.Open();
                            // Closing before .NET's event thread waits on the port
                            // deadlocks under Wine; EdiabasLib never closes that fast.
                            System.Threading.Thread.Sleep(200);
                        }
                    }
                    output.WriteLine("port=ok");
                }
                catch (Exception exception)
                {
                    output.WriteLine("port=" + exception.GetType().Name + ": " + exception.Message);
                    output.WriteLine("ports=" + string.Join(",", System.IO.Ports.SerialPort.GetPortNames()));
                }

                uint handle;
                output.WriteLine("init=" + __apiInit(out handle));
                output.WriteLine("version=" + Config(handle, "EdiabasVersion"));
                output.WriteLine("interface=" + Config(handle, "Interface"));
                __apiSetConfig(handle, "EcuPath", IstaRoot + @"\Ecu");
                __apiSetConfig(handle, "TracePath", @"C:\kdcan-smoke");
                __apiSetConfig(handle, "IfhTrace", "3");

                string ecu = args.Length > 0 ? args[0] : "MSV80";
                string job = args.Length > 1 ? args[1] : "IDENT";
                __apiJob(handle, ecu, job, "", "");
                int state;
                while ((state = __apiState(handle)) == 0)
                    System.Threading.Thread.Sleep(10);
                output.WriteLine("state=" + state);
                output.WriteLine("error=" + __apiErrorCode(handle));
                var text = new byte[256];
                __apiErrorText(handle, text, text.Length);
                output.WriteLine("errortext=" + Text(text));
                foreach (string name in new[] { "JOB_STATUS", "VARIANTE", "ID_BMW_NR", "ID_DATUM" })
                {
                    for (ushort set = 0; set < 2; set++)
                    {
                        var value = new byte[1024];
                        if (__apiResultText(handle, value, name, set, ""))
                            output.WriteLine("result." + name + "=" + Text(value));
                    }
                }
                __apiEnd(handle);
                output.WriteLine("done");
                return 0;
            }
            catch (Exception exception)
            {
                output.WriteLine("exception=" + exception);
                return 1;
            }
        }
    }
}
