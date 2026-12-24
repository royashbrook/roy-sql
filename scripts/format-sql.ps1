#requires -Version 7.0
param(
    [string]$Path,
    [Alias('check')][switch]$CheckOnly,
    [switch]$Strict,
    [string]$AssemblyPath = "$PSScriptRoot/lib/Microsoft.SqlServer.TransactSql.ScriptDom.dll"
)
$ErrorActionPreference = 'Stop'
try {
    if (!(Test-Path -LiteralPath $AssemblyPath -PathType Leaf)) { throw 'ScriptDOM is missing. Supply -AssemblyPath or install the pinned dependency (references/formatter.md).' }
    if ((Get-FileHash -LiteralPath $AssemblyPath -Algorithm SHA256).Hash -ne 'fb4581ca0c8b68612d9d8a05cac1194c038c6b0e86b4db41a3072d6f3190592b') { throw 'ScriptDOM does not match the pinned 180.18.1 assembly' }
    if (!('RoySql' -as [type])) {
        Add-Type -LiteralPath $AssemblyPath
        $references = @([IO.Directory]::GetFiles("$PSHOME/ref", '*.dll')) + (Resolve-Path -LiteralPath $AssemblyPath).Path
        Add-Type -Path "$PSScriptRoot/RoySql.cs" -ReferencedAssemblies $references
    }
    # Input is read as bytes and decoded here, never auto-detected: a byte order mark picks
    # UTF-8 or UTF-16, no mark means UTF-8, and each decoder throws on malformed input
    # instead of substituting a replacement character.
    function ConvertFrom-SqlBytes([byte[]]$Bytes) {
        if ($null -eq $Bytes) { return '' }
        $starts = { param([byte[]]$Mark) if ($Bytes.Length -lt $Mark.Length) { return $false }; for ($i = 0; $i -lt $Mark.Length; $i++) { if ($Bytes[$i] -ne $Mark[$i]) { return $false } }; $true }
        if ((& $starts 0xFF, 0xFE, 0x00, 0x00) -or (& $starts 0x00, 0x00, 0xFE, 0xFF)) { throw 'UTF-32 input is not read. Convert it to UTF-8 or UTF-16 and run again.' }
        $name, $skip, $encoding =
            if (& $starts 0xEF, 0xBB, 0xBF) { 'UTF-8', 3, [Text.UTF8Encoding]::new($false, $true) }
            elseif (& $starts 0xFF, 0xFE) { 'UTF-16 LE', 2, [Text.UnicodeEncoding]::new($false, $false, $true) }
            elseif (& $starts 0xFE, 0xFF) { 'UTF-16 BE', 2, [Text.UnicodeEncoding]::new($true, $false, $true) }
            else { 'UTF-8', 0, [Text.UTF8Encoding]::new($false, $true) }
        try { $encoding.GetString($Bytes, $skip, $Bytes.Length - $skip) }
        catch [Text.DecoderFallbackException] { throw "Input is not well-formed $name. It is read as UTF-8 unless it starts with a UTF-16 byte order mark. Convert it and run again." }
    }
    $sql = if ($Path) { ConvertFrom-SqlBytes ([IO.File]::ReadAllBytes($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))) }
    elseif ([Console]::IsInputRedirected) {
        $buffer = [IO.MemoryStream]::new()
        $stdin = [Console]::OpenStandardInput()
        try { $stdin.CopyTo($buffer) } finally { $stdin.Dispose() }
        ConvertFrom-SqlBytes $buffer.ToArray()
    }
    else { [Console]::In.ReadToEnd() }
    $warning = $null
    $formatted = [RoySql]::Format($sql, [bool]$Strict, [ref]$warning)
    if ($warning) { [Console]::Error.WriteLine($warning) }
    if ($CheckOnly) { if ($formatted -cne $sql) { exit 1 }; exit 0 }
    [Console]::Out.Write($formatted)
} catch {
    [Console]::Error.WriteLine($_.Exception.GetBaseException().Message)
    exit 2
}
