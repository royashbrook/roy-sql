#requires -Version 7.0
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'roy-sql-cli-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($root)
$inputFile = Join-Path $root 'input.sql'
$outputFile = Join-Path $root 'output.sql'
$badFile = Join-Path $root 'bad.sql'
$legacyFile = Join-Path $root 'legacy.sql'
$utf8 = [Text.UTF8Encoding]::new($false)
$sample = "SELECT N'café 日本語' AS Label FROM dbo.Items WHERE Kind != 'X' AND Id BETWEEN 1 AND 4"
[IO.File]::WriteAllText($inputFile, $sample, $utf8)
[IO.File]::WriteAllText($badFile, 'not the assembly', $utf8)
function Run([string[]]$Arguments, [string]$InputText = '', [byte[]]$InputBytes) {
    $info = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })))
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardInputEncoding = $utf8
    $info.StandardOutputEncoding = $utf8
    $info.StandardErrorEncoding = $utf8
    foreach ($arg in @('-NoLogo', '-NoProfile', '-File', "$PSScriptRoot/../scripts/format-sql.ps1") + $Arguments) { $info.ArgumentList.Add($arg) }
    $process = [Diagnostics.Process]::Start($info)
    try {
        if ($InputBytes) { $process.StandardInput.BaseStream.Write($InputBytes, 0, $InputBytes.Length); $process.StandardInput.BaseStream.Flush() }
        else { $process.StandardInput.Write($InputText) }
        $process.StandardInput.Close()
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(30000)) { $process.Kill($true); throw 'CLI timed out' }
        [pscustomobject]@{ code = $process.ExitCode; stdout = $out.GetAwaiter().GetResult(); stderr = $err.GetAwaiter().GetResult() }
    } finally { $process.Dispose() }
}
try {
    $file = Run @('-AssemblyPath', $AssemblyPath, '-Path', $inputFile)
    if ($file.code -ne 0 -or $file.stderr -or !$file.stdout.Contains('café 日本語')) { throw 'file/Unicode output failed' }
    $stdin = Run @('-AssemblyPath', $AssemblyPath) $sample
    if ($stdin.code -ne 0 -or $stdin.stderr -or $stdin.stdout -cne $file.stdout) { throw 'stdin/file mismatch' }
    [IO.File]::WriteAllText($outputFile, $file.stdout, $utf8)
    foreach ($case in @(@($inputFile, '1'), @($outputFile, '0'))) {
        $check = Run @('-AssemblyPath', $AssemblyPath, '-Path', $case[0], '-Check')
        if ($check.code -ne [int]$case[1] -or $check.stdout -or $check.stderr) { throw 'check exit/output contract failed' }
    }
    $repeat = Run @('-AssemblyPath', $AssemblyPath, '-Path', $outputFile)
    if ($repeat.code -ne 0 -or $repeat.stdout -cne $file.stdout) { throw 'CLI not idempotent' }
    $refused = Run @('-AssemblyPath', $AssemblyPath, '-Strict') 'select a into newtable from t'
    if ($refused.code -ne 2 -or $refused.stdout -or !$refused.stderr) { throw 'refusal leaked partial output' }
    $loose = Run @('-AssemblyPath', $AssemblyPath) 'select a from t limit 50;'
    if ($loose.code -ne 0 -or !$loose.stdout.Contains('limit') -or $loose.stderr -notmatch 'best-effort') { throw 'default fallback failed' }
    $looseRepeat = Run @('-AssemblyPath', $AssemblyPath) $loose.stdout
    if ($looseRepeat.code -ne 0 -or $looseRepeat.stdout -cne $loose.stdout) { throw 'fallback CLI is not stable' }
    $looseCheck = Run @('-AssemblyPath', $AssemblyPath, '-Check') $loose.stdout
    if ($looseCheck.code -ne 0 -or $looseCheck.stdout -or $looseCheck.stderr -notmatch 'best-effort') { throw 'fallback check contract failed' }
    $strict = Run @('-AssemblyPath', $AssemblyPath, '-Strict') 'select a from t limit 50;'
    if ($strict.code -ne 2 -or $strict.stdout -or $strict.stderr -notmatch 'T-SQL parse at 1:' -or $strict.stderr -notmatch 'Incorrect syntax' -or $strict.stderr -match 'Exception calling') { throw 'strict diagnostic failed' }
    $unclosed = Run @('-AssemblyPath', $AssemblyPath) "select 'unfinished"
    if ($unclosed.code -ne 0 -or $unclosed.stdout -cne "select 'unfinished" -or $unclosed.stderr -notmatch 'preserved unchanged') { throw 'damaged input fallback failed' }
    $missing = Run @('-AssemblyPath', $AssemblyPath, '-Path', (Join-Path $root 'missing.sql'))
    if ($missing.code -ne 2 -or $missing.stdout -or !$missing.stderr) { throw 'missing input was hidden' }
    foreach ($path in @((Join-Path $root 'missing.dll'), $badFile)) {
        $failed = Run @('-AssemblyPath', $path) $sample
        if ($failed.code -ne 2 -or $failed.stdout -or !$failed.stderr) { throw 'dependency refusal failed' }
    }
    if ([IO.File]::ReadAllText($inputFile) -cne $sample) { throw 'input changed' }
    # Encodings. Every fixture is written as bytes, so no editor or shell can re-encode it.
    # The byte order mark picks the decoder, and malformed input is refused: a damaged
    # literal must never be emitted.
    function Bytes { [byte[]]@($args | ForEach-Object { $_ }) }
    $ascii = [Text.Encoding]::ASCII
    $le = [Text.UnicodeEncoding]::new($false, $false)
    $be = [Text.UnicodeEncoding]::new($true, $false)
    $head = "select 'caf"
    $tail = "' as Label"
    $text = $head + [char]0xE9 + $tail
    $encodingFailures = [Collections.Generic.List[string]]::new()
    $checks = 15
    $malformed = [ordered]@{
        'UTF-8 without a mark, byte E9'           = Bytes $ascii.GetBytes($head) 0xE9 $ascii.GetBytes($tail)
        'UTF-8 with a mark, byte E9'              = Bytes 0xEF 0xBB 0xBF $ascii.GetBytes($head) 0xE9 $ascii.GetBytes($tail)
        'UTF-8 with a mark, cut-off sequence'     = Bytes 0xEF 0xBB 0xBF $ascii.GetBytes($head) 0xC3
        'UTF-16 LE, lone high surrogate'          = Bytes 0xFF 0xFE $le.GetBytes($head) 0x00 0xD8 $le.GetBytes($tail)
        'UTF-16 BE, lone high surrogate'          = Bytes 0xFE 0xFF $be.GetBytes($head) 0xD8 0x00 $be.GetBytes($tail)
        'UTF-16 LE, lone low surrogate'           = Bytes 0xFF 0xFE $le.GetBytes($head) 0x00 0xDC $le.GetBytes($tail)
        'UTF-16 LE, odd byte count'               = Bytes 0xFF 0xFE $le.GetBytes($text) 0x27
        'UTF-16 BE, odd byte count'               = Bytes 0xFE 0xFF $be.GetBytes($text) 0x27
        'UTF-32 LE is not read'                   = Bytes 0xFF 0xFE 0x00 0x00 ([Text.UTF32Encoding]::new($false, $false).GetBytes($text))
        'UTF-32 BE is not read'                   = Bytes 0x00 0x00 0xFE 0xFF ([Text.UTF32Encoding]::new($true, $false).GetBytes($text))
    }
    $wellFormed = [ordered]@{
        'UTF-8 without a mark' = Bytes $utf8.GetBytes($text)
        'UTF-8 with a mark'    = Bytes 0xEF 0xBB 0xBF $utf8.GetBytes($text)
        'UTF-16 LE'            = Bytes 0xFF 0xFE $le.GetBytes($text)
        'UTF-16 BE'            = Bytes 0xFE 0xFF $be.GetBytes($text)
    }
    $expected = "select`n    [Label] = 'caf" + [char]0xE9 + "'`n"
    # Run once from a file and once from stdin: both take the same path.
    foreach ($source in 'file', 'stdin') {
        foreach ($case in $malformed.GetEnumerator()) {
            $checks++
            if ($source -eq 'file') { [IO.File]::WriteAllBytes($legacyFile, $case.Value); $got = Run @('-AssemblyPath', $AssemblyPath, '-Path', $legacyFile) }
            else { $got = Run @('-AssemblyPath', $AssemblyPath) -InputBytes $case.Value }
            if ($got.code -ne 2 -or $got.stdout -or $got.stderr -notmatch 'not well-formed|not read') { $encodingFailures.Add("$source, $($case.Key): not refused, exit $($got.code), stdout [$($got.stdout)], stderr [$($got.stderr.Trim())]") }
        }
        foreach ($case in $wellFormed.GetEnumerator()) {
            $checks++
            if ($source -eq 'file') { [IO.File]::WriteAllBytes($legacyFile, $case.Value); $got = Run @('-AssemblyPath', $AssemblyPath, '-Path', $legacyFile) }
            else { $got = Run @('-AssemblyPath', $AssemblyPath) -InputBytes $case.Value }
            if ($got.code -ne 0 -or $got.stderr -or $got.stdout -cne $expected) { $encodingFailures.Add("$source, $($case.Key): exit $($got.code), stdout [$($got.stdout)], stderr [$($got.stderr.Trim())]") }
        }
    }
    if ($encodingFailures.Count) { throw "$($encodingFailures.Count) encoding checks failed:`n" + ($encodingFailures -join "`n") }
    "$checks CLI checks passed"
} finally {
    Remove-Item -LiteralPath $inputFile, $outputFile, $badFile, $legacyFile -ErrorAction SilentlyContinue
    [IO.Directory]::Delete($root)
}
