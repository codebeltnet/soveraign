using System.Globalization;
using System.Runtime.InteropServices;
using System.Text.Json;

var tfm =
#if NET11_0
    "net11.0";
#elif NET10_0
    "net10.0";
#else
    "unknown";
#endif

var culture = new CultureInfo("da-DK");
var formatted = 1234.56m.ToString("N2", culture);
if (formatted != "1.234,56")
{
    Console.Error.WriteLine($"Unexpected ICU formatting result: '{formatted}'");
    return 1;
}

var payload = JsonSerializer.Serialize(new
{
    tfm,
    framework = RuntimeInformation.FrameworkDescription,
    arch = RuntimeInformation.ProcessArchitecture.ToString(),
    os = RuntimeInformation.OSDescription
});

Console.WriteLine($"SMOKE_OK|{tfm}|{payload}");
return 0;
