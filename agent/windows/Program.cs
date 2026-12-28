// Агент SysAdmin Tool для Windows: служба без окна, запускается вместе с системой и отвечает на замеры «Скорость LAN».
// Обмен и проверка кода — общие с программой (windows/Core/LanSpeed.cs). Собирается agent/build.sh.
using System.ComponentModel;
using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.ServiceProcess;
using System.Text;
using SysAdminTool.Core;

namespace SysAdminTool.Core
{
    public enum RTone { Plain, Good, Warn, Bad, Accent, Muted }
}

namespace SysAdminAgent
{
    static class Program
    {
        const string Id = "SysAdminAgent", Title = "SysAdmin Agent";
        const string UninstallKey = @"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\" + Id;
        // Всё лежит в Program Files: туда, в отличие от ProgramData, обычный пользователь ничего не подложит.
        static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), Id);
        static readonly string Exe = Path.Combine(Folder, Id + ".exe"), CodeFile = Path.Combine(Folder, "code.txt"), LogFile = Path.Combine(Folder, "agent.log");
        static string[] _args = [];
        static readonly Firewall Fw = new(Title, Exe, LanSpeed.Port, (exe, a) => Run(exe, a), () => OperatingSystem.IsWindows() ? Firewall.Registry() : []);

        sealed class Fail(string text) : Exception(text);

        static int Main(string[] args)
        {
            _args = args;
            var command = args.FirstOrDefault(a => !a.StartsWith('-')) ?? "";
            if (command == "service")
            {
                if (OperatingSystem.IsWindows()) ServiceBase.Run(new Agent());
                return 0;
            }
            Console.OutputEncoding = new UTF8Encoding(false);
            try
            {
                if (command == "run") { RunHere(); return 0; }
                if (command is not ("" or "menu" or "install" or "uninstall" or "status" or "newcode" or "firewall")) { Help(); return command == "help" ? 0 : 1; }
                if (!OperatingSystem.IsWindows()) throw new Fail("Служба работает только в Windows. Здесь доступна команда run");
                if (command == "" && Console.IsInputRedirected) { Help(); return 1; }
                if (!Environment.IsPrivilegedProcess) return Elevate(command);
                switch (command)
                {
                    case "install": Install(); break;
                    case "uninstall": Uninstall(); break;
                    case "status": Status(); break;
                    case "newcode": NewCode(); break;
                    case "firewall": FirewallMenu(); break;
                    default: Menu(); break;
                }
                Pause();
                return 0;
            }
            catch (Exception e) when (e is Fail or LanSpeedException or IOException or UnauthorizedAccessException)
            {
                Console.Error.WriteLine(e.Message);
                Pause();
                return 1;
            }
        }

        static void Help() => Console.WriteLine($"""
            Агент SysAdmin Tool: отвечает на замеры «Скорость LAN» без открытой программы.

              SysAdminAgent.exe                         меню
              SysAdminAgent.exe install [--code КОД]    установить службу и запускать вместе с системой
              SysAdminAgent.exe status                  работает ли, адрес и код
              SysAdminAgent.exe newcode [--code КОД]    сменить код
              SysAdminAgent.exe firewall                проверить правило брандмауэра и поставить заново
              SysAdminAgent.exe uninstall               удалить полностью
              SysAdminAgent.exe run [--code КОД]        поработать без установки, до Ctrl+C

            Правило брандмауэра добавляется само и действует в частных сетях и сетях домена.
            Ключ --public (для install и firewall) открывает порт и в общедоступных, --private закрывает обратно.

            Порт {LanSpeed.Port}, TCP и UDP. Пускает только из локальной сети и только по коду.
            """);

        static string? Option(string name)
        {
            var i = Array.IndexOf(_args, name);
            return i < 0 ? null : i + 1 < _args.Length ? _args[i + 1] : throw new Fail($"После {name} нужно значение");
        }

        static void Pause()
        {
            if (!_args.Contains("--pause") || Console.IsInputRedirected) return;
            Console.Write("\nНажмите Enter, чтобы закрыть окно.");
            Console.ReadLine();
        }

        /// <summary>Повторный запуск с правами администратора: Windows покажет свой запрос.</summary>
        static int Elevate(string command)
        {
            var psi = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = true, Verb = "runas" };
            foreach (var a in command == "" ? ["menu"] : _args) psi.ArgumentList.Add(a);
            if (command is not ("" or "menu")) psi.ArgumentList.Add("--pause");
            try { using var p = Process.Start(psi)!; p.WaitForExit(); return p.ExitCode; }
            catch (Win32Exception) { throw new Fail("Нужны права администратора: разрешите запуск в запросе Windows"); }
        }

        static void Menu()
        {
            while (true)
            {
                var installed = SavedCode() != null;
                Console.WriteLine($"\n{Title}: {(installed ? "установлен" : "не установлен")}\n");
                Console.WriteLine(installed ? "  1 — состояние, адрес и код\n  2 — сменить код\n  3 — обновить агента этим файлом\n  4 — удалить\n  5 — брандмауэр\n  0 — выход" : "  1 — установить\n  0 — выход");
                Console.Write("\nВыберите: ");
                var k = Console.ReadLine()?.Trim();
                if (k is null or "0" or "") return;
                try
                {
                    switch (installed, k)
                    {
                        case (false, "1") or (true, "3"): Install(); break;
                        case (true, "1"): Status(); break;
                        case (true, "2"): NewCode(); break;
                        case (true, "4"): Uninstall(); break;
                        case (true, "5"): FirewallMenu(); break;
                    }
                }
                catch (Exception e) when (e is Fail or LanSpeedException or IOException or UnauthorizedAccessException) { Console.WriteLine(e.Message); }
            }
        }

        static string Checked(string s)
        {
            var c = LanCode.Clean(s);
            if (c.Length < LanCode.Minimum || !s.All(x => char.IsAsciiLetterOrDigit(x) || x is '-' or ' ')) throw new Fail($"Код: не короче {LanCode.Minimum} знаков, только латинские буквы и цифры");
            return c;
        }

        static string? SavedCode()
        {
            try { var c = LanCode.Clean(File.ReadAllText(CodeFile)); return c.Length >= LanCode.Minimum ? c : null; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
        }

        static string AskCode()
        {
            if (Console.IsInputRedirected) return LanCode.Make();
            Console.Write($"Свой код доступа (от {LanCode.Minimum} латинских букв и цифр) или Enter, чтобы создать случайный: ");
            var s = (Console.ReadLine() ?? "").Trim();
            return s.Length == 0 ? LanCode.Make() : Checked(s);
        }

        static void Install()
        {
            var code = Option("--code") is { } c ? Checked(c) : SavedCode() ?? AskCode();
            var me = Environment.ProcessPath!;
            StopService();
            Directory.CreateDirectory(Folder);
            if (!string.Equals(me, Exe, StringComparison.OrdinalIgnoreCase)) CopyExe(me);
            SaveCode(code);
            if (!File.Exists(LogFile)) File.WriteAllText(LogFile, "");
            Must("Не удалось задать права на журнал", "icacls.exe", LogFile, "/grant:r", "*S-1-5-19:M");

            // LocalService — встроенная учётная запись с наименьшими правами.
            var bin = $"\"{Exe}\" service";
            if (Run("sc.exe", "query", Id).Code == 0) Must("Не удалось изменить службу", "sc.exe", "config", Id, "binPath=", bin, "start=", "auto", "obj=", @"NT AUTHORITY\LocalService");
            else Must("Не удалось создать службу", "sc.exe", "create", Id, "binPath=", bin, "start=", "auto", "obj=", @"NT AUTHORITY\LocalService", "DisplayName=", Title);
            Run("sc.exe", "description", Id, "Отвечает на замеры «Скорость LAN» из SysAdmin Tool. Только локальная сеть, только по коду доступа.");
            Run("sc.exe", "failure", Id, "reset=", "86400", "actions=", "restart/5000/restart/30000/restart/60000");

            // Обновление не меняет прежний выбор про общедоступные сети. С --code установка идёт без вопросов.
            OpenPort(Wanted() ?? (Fw.Read().Public || (Option("--code") == null && PublicNetwork() && AskPublic())));

            void Reg(string name, string type, string value) => Run("reg.exe", "add", UninstallKey, "/v", name, "/t", type, "/d", value, "/f");
            Reg("DisplayName", "REG_SZ", Title);
            Reg("DisplayVersion", "REG_SZ", Assembly.GetExecutingAssembly().GetName().Version?.ToString(2) ?? "");
            Reg("Publisher", "REG_SZ", "SysAdmin Tool");
            Reg("DisplayIcon", "REG_SZ", Exe);
            Reg("UninstallString", "REG_SZ", $"\"{Exe}\" uninstall");
            Reg("NoModify", "REG_DWORD", "1");
            Reg("NoRepair", "REG_DWORD", "1");

            Must("Служба не запустилась", "sc.exe", "start", Id);
            Console.WriteLine(Answers(code, 20) is { } e ? $"Агент установлен, но пока не отвечает: {e}\nЖурнал: {LogFile}" : "Агент установлен и отвечает. Он запускается вместе с системой.");
            Summary(code);
        }

        /// <summary>Служба отпускает файл не сразу после остановки, поэтому несколько попыток.</summary>
        static void CopyExe(string from)
        {
            for (var i = 0; ; i++)
                try { File.Copy(from, Exe, true); break; }
                catch (IOException) when (i < 20) { Thread.Sleep(500); }
            // Метка «скачано из интернета» установленной копии не нужна.
            try { File.Delete(Exe + ":Zone.Identifier"); } catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException) { }
        }

        /// <summary>Сначала права на пустой файл, потом сам код: читать его могут только администраторы, система и служба.</summary>
        static void SaveCode(string code)
        {
            File.Delete(CodeFile);
            File.WriteAllText(CodeFile, "");
            Must("Не удалось защитить файл с кодом", "icacls.exe", CodeFile, "/inheritance:r", "/grant:r", "*S-1-5-18:F", "*S-1-5-32-544:F", "*S-1-5-19:R");
            File.WriteAllText(CodeFile, code);
        }

        static void StopService()
        {
            if (!OperatingSystem.IsWindows() || Run("sc.exe", "query", Id).Code != 0) return;
            try
            {
                using var s = new ServiceController(Id);
                if (s.Status == ServiceControllerStatus.Stopped) return;
                if (s.Status != ServiceControllerStatus.StopPending) s.Stop();
                s.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(20));
            }
            catch (Exception e) when (e is InvalidOperationException or Win32Exception or System.ServiceProcess.TimeoutException) { throw new Fail($"Не удалось остановить службу: {e.Message}"); }
        }

        static void Uninstall()
        {
            StopService();
            if (Run("sc.exe", "query", Id).Code == 0) Must("Не удалось удалить службу", "sc.exe", "delete", Id);
            Fw.Remove();
            Run("reg.exe", "delete", UninstallKey, "/f");
            File.Delete(CodeFile); File.Delete(LogFile);
            if (string.Equals(Environment.ProcessPath, Exe, StringComparison.OrdinalIgnoreCase))
                // Запущенный файл сам себя удалить не может: это сделает cmd, когда окно закроется.
                Process.Start(new ProcessStartInfo("cmd.exe") { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Environment.SystemDirectory,
                    Arguments = $"/d /c \"for /l %i in (1,1,60) do if exist \"{Exe}\" (del /q \"{Exe}\" 2>nul & ping -n 2 127.0.0.1 >nul) & rmdir \"{Folder}\"\"" });
            else if (Directory.Exists(Folder))
            {
                for (var i = 0; ; i++)
                    try { File.Delete(Exe); break; }
                    catch (Exception e) when (i < 20 && e is IOException or UnauthorizedAccessException) { Thread.Sleep(500); }
                try { Directory.Delete(Folder); } catch (IOException) { }
            }
            Console.WriteLine("Агент удалён: служба, правило брандмауэра, код и журнал.");
        }

        /// <summary>Выбор из командной строки или null.</summary>
        static bool? Wanted() => _args.Contains("--public") ? true : _args.Contains("--private") ? false : null;

        static bool PublicNetwork() => Run("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", "(Get-NetConnectionProfile).NetworkCategory").Out.Contains("Public");

        static bool AskPublic()
        {
            if (Console.IsInputRedirected) return false;
            Console.Write($"""

                Эта сеть помечена в Windows как общедоступная, в таких сетях порт закрыт.
                Если это ваша сеть, лучше сделать её частной в «Параметрах Windows». Или откройте порт {LanSpeed.Port} и в общедоступных сетях:
                тогда агент будет отвечать и в чужих, например в гостинице, но по-прежнему только по коду.
                  1 — открыть и в общедоступных, Enter — только в частных: 
                """);
            return Console.ReadLine()?.Trim() == "1";
        }

        static void OpenPort(bool everywhere)
        {
            if (Fw.Allow(everywhere) is { } e) throw new Fail($"Не удалось добавить правило брандмауэра: {e}");
            Console.WriteLine($"Брандмауэр: порт {LanSpeed.Port} открыт {(everywhere ? "во всех сетях" : "в частных сетях и сетях домена")}.");
        }

        /// <summary>Правило могли удалить, выключить или перекрыть запрещающим: ставим заново.</summary>
        static void RepairFirewall()
        {
            var s = Fw.Read();
            if (s.Good) return;
            Console.WriteLine(s.Blocked ? "Брандмауэр запрещал агенту подключения, исправляю." : "Правила брандмауэра не было, добавляю.");
            OpenPort(s.Public);
        }

        static void FirewallMenu()
        {
            if (SavedCode() == null) throw new Fail("Агент не установлен");
            OpenPort(Wanted() ?? (PublicNetwork() ? AskPublic() : Fw.Read().Public));
        }

        static void Status()
        {
            var code = SavedCode() ?? throw new Fail("Агент не установлен");
            RepairFirewall();
            Console.WriteLine(Answers(code, 1) is { } e ? $"Агент установлен, но не отвечает: {e}\nЖурнал: {LogFile}" : "Агент работает.");
            Summary(code);
        }

        static void NewCode()
        {
            if (SavedCode() == null) throw new Fail("Агент не установлен");
            var code = Option("--code") is { } c ? Checked(c) : AskCode();
            StopService(); SaveCode(code); RepairFirewall();
            Must("Служба не запустилась", "sc.exe", "start", Id);
            Console.WriteLine("Код изменён, старый больше не подходит.");
            Summary(code);
        }

        static string? Answers(string code, int seconds)
        {
            var last = "";
            for (var i = 0; i < seconds; i++)
            {
                try { new LanSpeedClient(CancellationToken.None, code).Probe("127.0.0.1", LanSpeed.Port); return null; } catch (LanSpeedException e) { last = e.Message; }
                if (i + 1 < seconds) Thread.Sleep(1000);
            }
            return last;
        }

        static void Summary(string code)
        {
            var own = string.Join(", ", LanSpeed.OwnAddresses().Take(3));
            Console.WriteLine($"""

                  Имя:          {LanSpeed.DeviceName}
                  Адрес:        {(own.Length == 0 ? "не найден, проверьте подключение к сети" : own)}
                  Код доступа:  {LanCode.Pretty(code)}

                В SysAdmin Tool откройте «Скорость LAN», введите код в поле «Код агента», нажмите «Найти» и «Начать замер».
                """);
            if (OperatingSystem.IsWindows() && !Fw.Read().Public && PublicNetwork())
                Console.WriteLine("\nСеть помечена в Windows как общедоступная, поэтому брандмауэр не пустит к агенту. Если это ваша сеть, сделайте её частной:\n«Параметры → Сеть и Интернет → свойства подключения → Частная сеть». Или откройте порт и в общедоступных: SysAdminAgent.exe firewall --public");
        }

        static void RunHere()
        {
            var port = LanSpeed.Port;
            if (Option("--port") is { } p && (!int.TryParse(p, out port) || port is < 1 or > 65535)) throw new Fail("Неверный порт");
            var code = Option("--code") is { } c ? Checked(c) : LanCode.Make();
            Console.WriteLine($"Код доступа: {LanCode.Pretty(code)}. Остановить: Ctrl+C");
            Serve(code, port, Console.WriteLine, CancellationToken.None);
        }

        /// <summary>Приём замеров до остановки. Если порт занят открытой программой, ждёт, когда он освободится.</summary>
        static void Serve(string code, int port, Action<string> write, CancellationToken stop)
        {
            void Log(string t) => write($"{DateTime.Now:yyyy-MM-dd HH:mm:ss}  {t}");
            var s = new LanSpeedServer(code, agent: true);
            var waiting = false;
            while (true)
                try { s.Start(port, 2000); break; }
                catch (LanSpeedException e)
                {
                    if (!waiting) { Log(e.Message + ". Жду, когда порт освободится"); waiting = true; }
                    if (stop.WaitHandle.WaitOne(10_000)) return;
                }
            Log($"Агент запущен, порт {port}");
            int tests = 0, denied = 0; long? reported = null;
            while (!stop.WaitHandle.WaitOne(1000))
            {
                var st = s.Snapshot();
                if (st.Tests > tests) { tests = st.Tests; Log($"Подключение: {st.Ip}{(st.Peer.Length == 0 ? "" : $" «{st.Peer}»")}"); }
                // Не чаще раза в минуту, чтобы чужие попытки не раздували журнал.
                if (st.Denied > denied && (reported is not { } t || Environment.TickCount64 - t > 60_000))
                {
                    Log($"Неверный код: {st.DeniedIp}, попыток: {st.Denied - denied}"); denied = st.Denied; reported = Environment.TickCount64;
                }
            }
            s.Stop();
        }

        [SupportedOSPlatform("windows")]
        sealed class Agent : ServiceBase
        {
            readonly CancellationTokenSource _stop = new();
            Thread? _work;

            public Agent() { ServiceName = Id; CanShutdown = true; }

            protected override void OnStart(string[] args)
            {
                var code = SavedCode() ?? throw new InvalidOperationException("Код доступа не найден, установите агента заново");
                try { if (new FileInfo(LogFile) is { Exists: true, Length: > 1_000_000 }) File.WriteAllText(LogFile, ""); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
                _work = new Thread(() => Serve(code, LanSpeed.Port, Write, _stop.Token)) { IsBackground = true };
                _work.Start();
            }

            static void Write(string s) { try { File.AppendAllText(LogFile, s + Environment.NewLine); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }

            protected override void OnStop() { _stop.Cancel(); _work?.Join(3000); }
            protected override void OnShutdown() => OnStop();
        }

        [DllImport("kernel32.dll")] static extern uint GetOEMCP();

        /// <summary>Системные утилиты запускаются из System32 по полному пути: подложенная рядом с агентом программа не сработает.</summary>
        static (int Code, string Out) Run(string exe, params string[] args)
        {
            Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
            var dir = exe == "powershell.exe" ? Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0") : Environment.SystemDirectory;
            Encoding enc; try { enc = Encoding.GetEncoding((int)GetOEMCP()); } catch (Exception e) when (e is ArgumentException or NotSupportedException) { enc = Encoding.UTF8; }
            var psi = new ProcessStartInfo(Path.Combine(dir, exe)) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = enc, StandardErrorEncoding = enc };
            foreach (var a in args) psi.ArgumentList.Add(a);
            try
            {
                using var p = Process.Start(psi)!;
                var err = p.StandardError.ReadToEndAsync(); var o = p.StandardOutput.ReadToEnd();
                p.WaitForExit();
                return (p.ExitCode, (o + err.Result).Trim());
            }
            catch (Win32Exception e) { return (-1, e.Message); }
        }

        static void Must(string what, string exe, params string[] args)
        {
            var r = Run(exe, args);
            if (r.Code != 0) throw new Fail($"{what}: {r.Out}");
        }
    }
}
