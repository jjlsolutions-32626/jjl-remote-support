// What the support screens can read from, and change on, this PC.
import 'dart:convert';
import 'dart:io';

class Fix {
  final String id;
  final String title;
  final String detail;
  final bool admin;
  final String script;
  const Fix(this.id, this.title, this.detail, this.script, {this.admin = false});
}

/// The only changes the support screens can make. The hub can name one of these
/// ids, never a command. Keep the ids in step with hub/fixes.py in jjl-support-hub.
const List<Fix> kFixes = [
  Fix('restart-print-spooler', 'Restart printing',
      'Restarts the Windows print service. Only printing is affected.',
      r'Restart-Service -Name Spooler -Force',
      admin: true),
  Fix('clear-print-queue', 'Clear the print queue',
      "Cancels every waiting print job. You'll need to print those documents again.",
      r'''Stop-Service -Name Spooler -Force
try { Get-ChildItem -LiteralPath "$env:SystemRoot\System32\spool\PRINTERS" -File | Remove-Item -Force }
finally { Start-Service -Name Spooler }''',
      admin: true),
  Fix('flush-dns', 'Reset website lookups',
      "Clears saved website addresses. Nothing you've saved is removed.",
      r'Clear-DnsClientCache'),
  Fix('clear-temp-files', 'Clean up temporary files',
      "Deletes your temporary files older than 7 days. Your documents aren't touched.",
      r'''$root = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
if ($root -notmatch '\\Temp\\([0-9]+\\)?$') { throw 'Unexpected temp folder.' }
$cut = (Get-Date).AddDays(-7); $freed = 0
# Links are skipped so nothing outside the temp folder can be reached through one.
$dirs = New-Object Collections.Stack; $dirs.Push($root)
while ($dirs.Count) {
  foreach ($i in @(Get-ChildItem -LiteralPath $dirs.Pop() -Force -ErrorAction SilentlyContinue)) {
    if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
    if ($i.PSIsContainer) { $dirs.Push($i.FullName); continue }
    if ($i.LastWriteTime -lt $cut) {
      $n = $i.Length
      try { Remove-Item -LiteralPath $i.FullName -Force; $freed += $n } catch {}
    }
  }
}
'Freed {0:N0} MB.' -f ($freed / 1MB)'''),
  Fix('restart-explorer', 'Restart the desktop and taskbar',
      'The taskbar disappears for a few seconds. Open folder windows close; other programs stay open.',
      r'''$s = (Get-Process -Id $PID).SessionId
Get-Process explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $s } | Stop-Process -Force
Start-Sleep -Seconds 3
if (-not (Get-Process explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $s })) { Start-Process explorer.exe }'''),
  Fix('restart-audio', 'Restart sound',
      'Restarts the Windows sound service. Sound cuts out for a moment.',
      r'Restart-Service -Name Audiosrv -Force',
      admin: true),
  Fix('resync-clock', 'Correct the clock', "Sets this PC's clock from its time server.",
      r"Start-Service -Name W32Time; w32tm.exe /resync | Out-Null; if ($LASTEXITCODE) { throw 'resync failed' }",
      admin: true),
];

class PsResult {
  final int code;
  final String output;
  const PsResult(this.code, this.output);
  bool get ok => code == 0;
}

String get _ps =>
    '${Platform.environment['SystemRoot'] ?? r'C:\Windows'}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';

const _header =
    r"$ProgressPreference='SilentlyContinue'; $ErrorActionPreference='Stop'; [Console]::OutputEncoding=[Text.Encoding]::UTF8;";

String encodeScript(String script) {
  final bytes = <int>[];
  for (final unit in '$_header\n$script'.codeUnits) {
    bytes
      ..add(unit & 0xff)
      ..add(unit >> 8);
  }
  return base64.encode(bytes);
}

Future<PsResult> runPowerShell(String script, {int seconds = 60}) async {
  if (!Platform.isWindows) return const PsResult(1, 'This only works on Windows.');
  final p = await Process.start(_ps, [
    '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', //
    '-EncodedCommand', encodeScript(script)
  ]);
  await p.stdin.close();
  final out = p.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
  final err = p.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
  final code = await p.exitCode.timeout(Duration(seconds: seconds), onTimeout: () {
    p.kill();
    return -1;
  });
  if (code == -1) return const PsResult(1, 'That took too long, so it was stopped.');
  final text = await out;
  return PsResult(code, (code == 0 ? text : text + await err).trim());
}

/// Runs one script with admin rights. Windows asks the person to approve it.
Future<PsResult> runElevated(String script) async {
  // The elevated window's text can't be read from here, so only its exit code comes back.
  final inner = encodeScript('try { $script; exit 0 } catch { exit 1 }');
  final r = await runPowerShell(
      "try { \$p = Start-Process -FilePath '$_ps' -Verb RunAs -WindowStyle Hidden -Wait -PassThru "
      "-ArgumentList '-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $inner' } catch { exit 223 }\n"
      'exit \$p.ExitCode',
      seconds: 180);
  if (r.code == 223) return const PsResult(223, 'Admin approval was not given.');
  return PsResult(r.code, r.ok ? 'Completed.' : 'Windows reported an error.');
}

Future<PsResult> runFix(Fix fix) =>
    fix.admin ? runElevated(fix.script) : runPowerShell(fix.script, seconds: 120);

/// Read-only. Each part is separate so one failure doesn't lose the rest.
const snapshotScript = r'''
$r = [ordered]@{}
function Part($name, $block) { try { $script:r[$name] = & $block } catch { $script:r[$name] = $null } }
Part 'os' { $o = Get-CimInstance Win32_OperatingSystem; "$($o.Caption) (build $($o.BuildNumber))" }
Part 'model' { $c = Get-CimInstance Win32_ComputerSystem; "$($c.Manufacturer) $($c.Model)" }
Part 'lastBoot' { (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('yyyy-MM-dd HH:mm') }
Part 'memTotalGB' { [math]::Round((Get-CimInstance Win32_OperatingSystem).TotalVisibleMemorySize / 1MB, 1) }
Part 'memFreeGB' { [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB, 1) }
Part 'diskTotalGB' { [math]::Round((Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").Size / 1GB, 1) }
Part 'diskFreeGB' { [math]::Round((Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace / 1GB, 1) }
Part 'diskHealth' { @(Get-PhysicalDisk | ForEach-Object { "$($_.FriendlyName): $($_.HealthStatus)" }) }
Part 'pendingRestart' { (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') }
Part 'services' { $h = [ordered]@{}; foreach ($n in 'Spooler','Audiosrv','Dnscache','W32Time','wuauserv','WinDefend') { $s = Get-Service $n -ErrorAction SilentlyContinue; if ($s) { $h[$n] = "$($s.Status)" } }; $h }
Part 'printers' { @(Get-CimInstance Win32_Printer | Select-Object -First 10 | ForEach-Object { "$($_.Name): status $($_.PrinterStatus), offline $($_.WorkOffline), default $($_.Default)" }) }
Part 'waitingPrintJobs' { @(Get-CimInstance Win32_PrintJob).Count }
Part 'network' { @(Get-NetAdapter -Physical | ForEach-Object { "$($_.Name): $($_.Status) $($_.LinkSpeed)" }) }
Part 'internetByAddress' { $t = New-Object Net.Sockets.TcpClient; try { $t.ConnectAsync('1.1.1.1', 443).Wait(3000) -and $t.Connected } finally { $t.Close() } }
Part 'internetByName' { [bool](Resolve-DnsName -Name 'www.microsoft.com' -Type A -DnsOnly -QuickTimeout) }
Part 'topMemory' { @(Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 8 | ForEach-Object { "$($_.ProcessName): $([math]::Round($_.WorkingSet64 / 1MB)) MB" }) }
Part 'recentErrors' { @(Get-WinEvent -FilterHashtable @{ LogName = 'System','Application'; Level = 1,2; StartTime = (Get-Date).AddDays(-2) } -MaxEvents 15 -ErrorAction SilentlyContinue | ForEach-Object { $m = "$($_.Message)" -replace '\s+', ' '; "$($_.TimeCreated.ToString('MM-dd HH:mm')) $($_.ProviderName) $($_.Id): $($m.Substring(0, [math]::Min(300, $m.Length)))" }) }
$r | ConvertTo-Json -Depth 4 -Compress
''';

Future<Map<String, dynamic>> collectDiagnostics(String remoteId) async {
  final base = <String, dynamic>{
    'hostname': Platform.localHostname,
    'remoteId': remoteId,
    'collectedAt': DateTime.now().toUtc().toIso8601String(),
  };
  final r = await runPowerShell(snapshotScript);
  try {
    base.addAll(jsonDecode(r.output) as Map<String, dynamic>);
  } catch (_) {
    base['collectError'] = r.output.length > 500 ? r.output.substring(0, 500) : r.output;
  }
  return base;
}

/// The screen the mouse is on, as a base64 JPEG no wider than 1600 pixels.
const screenshotScript = r'''
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace JJL -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
[void][JJL.Dpi]::SetProcessDPIAware()
$b = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position).Bounds
$full = New-Object Drawing.Bitmap $b.Width, $b.Height
$g = [Drawing.Graphics]::FromImage($full)
$g.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
$scale = [math]::Min(1, 1600 / $b.Width)
$small = New-Object Drawing.Bitmap $full, ([int]($b.Width * $scale)), ([int]($b.Height * $scale))
$ms = New-Object IO.MemoryStream
$small.Save($ms, [Drawing.Imaging.ImageFormat]::Jpeg)
[Convert]::ToBase64String($ms.ToArray())
''';
