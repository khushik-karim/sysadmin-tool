using System.Runtime.Versioning;

namespace SysAdminAgent;

/// <summary>Правило брандмауэра Windows для агента. Состояние читается из реестра: вывод netsh зависит от языка системы.</summary>
sealed class Firewall(string title, string exe, int port, Func<string, string[], (int Code, string Out)> run, Func<IEnumerable<string>> stored)
{
    const string Lan = "10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,169.254.0.0/16,100.64.0.0/10";
    const string Key = @"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules";

    /// <param name="Open">Порт открыт для TCP и UDP в частных сетях.</param>
    /// <param name="Public">То же и в общедоступных.</param>
    /// <param name="Blocked">Есть запрещающее правило для агента: оно сильнее разрешающего.</param>
    public readonly record struct State(bool Open, bool Public, bool Blocked) { public bool Good => Open && !Blocked; }

    [SupportedOSPlatform("windows")]
    public static IEnumerable<string> Registry()
    {
        using var k = Microsoft.Win32.Registry.LocalMachine.OpenSubKey(Key);
        return k == null ? [] : k.GetValueNames().Select(n => k.GetValue(n) as string ?? "").ToList();
    }

    public State Read()
    {
        HashSet<string> open = [], pub = []; var blocked = false;
        foreach (var s in stored())
        {
            // v2.33|Action=Allow|Active=TRUE|Dir=In|Protocol=6|Profile=Domain|Profile=Private|LPort=47813|App=C:\…|Name=…|
            var f = s.Split('|').Select(x => x.Split('=', 2)).Where(x => x.Length == 2).ToLookup(x => x[0], x => x[1], StringComparer.OrdinalIgnoreCase);
            bool Is(string k, string v) => string.Equals(f[k].FirstOrDefault(), v, StringComparison.OrdinalIgnoreCase);
            if (!Is("Active", "TRUE") || !Is("Dir", "In") || !string.Equals(Environment.ExpandEnvironmentVariables(f["App"].FirstOrDefault() ?? ""), exe, StringComparison.OrdinalIgnoreCase)) continue;
            if (Is("Action", "Block")) { blocked = true; continue; }
            if (!Is("Action", "Allow") || !Is("LPort", $"{port}") || f["Protocol"].FirstOrDefault() is not ("6" or "17")) continue;
            var proto = f["Protocol"].First();
            // Профили не указаны — правило действует во всех сетях.
            if (!f["Profile"].Any() || f["Profile"].Contains("Private", StringComparer.OrdinalIgnoreCase)) open.Add(proto);
            if (!f["Profile"].Any() || f["Profile"].Contains("Public", StringComparer.OrdinalIgnoreCase)) pub.Add(proto);
        }
        return new(open.Count == 2, pub.Count == 2, blocked);
    }

    /// <summary>Ставит правило заново. Текст ошибки или null.</summary>
    public string? Allow(bool everywhere)
    {
        Remove();
        foreach (var proto in new[] { "TCP", "UDP" })
        {
            var r = run("netsh.exe", ["advfirewall", "firewall", "add", "rule", $"name={title}", "dir=in", "action=allow", $"program={exe}", $"protocol={proto}", $"localport={port}",
                $"profile=private,domain{(everywhere ? ",public" : "")}", $"remoteip={Lan}"]);
            if (r.Code != 0) return r.Out;
        }
        return null;
    }

    /// <summary>Свои правила и любые другие входящие правила для файла агента, в том числе запрещающие.</summary>
    public void Remove()
    {
        run("netsh.exe", ["advfirewall", "firewall", "delete", "rule", $"name={title}"]);
        run("netsh.exe", ["advfirewall", "firewall", "delete", "rule", "name=all", "dir=in", $"program={exe}"]);
    }
}
