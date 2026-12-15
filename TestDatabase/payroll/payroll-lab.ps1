#Requires -Version 7
<#
  TestDatabase/payroll/payroll-lab.ps1 -- Windows wrapper for the payroll lab.

  Wraps TestDatabase/payroll/payroll-lab.sh so the same actions work from
  PowerShell 7.  Finds Git Bash, checks Docker Desktop for the actions that need
  it, and calls the shell entry point with the same arguments.

      .\TestDatabase\payroll\payroll-lab.ps1 up
      .\TestDatabase\payroll\payroll-lab.ps1 seed -Scale small
      .\TestDatabase\payroll\payroll-lab.ps1 verify
      .\TestDatabase\payroll\payroll-lab.ps1 samples
      .\TestDatabase\payroll\payroll-lab.ps1 cleanup
#>
[CmdletBinding()]
param(
	[Parameter(Mandatory = $true, Position = 0)]
	[ValidateSet('up', 'seed', 'verify', 'status', 'credentials', 'samples', 'madql',
		'tests', 'bench', 'down', 'cleanup', 'reset', 'help')]
	[string]$Action,

	[ValidateSet('small', 'large', '1k', '10k', '100k', '1m', 'all', 'all+1m')]
	[string]$Scale,

	[string]$PdfMaxRows,

	[switch]$ShowSecrets,
	[switch]$KeepState,

	[Parameter(ValueFromRemainingArguments = $true)]
	[string[]]$Rest
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$bash = $null
$candidate = 'C:\Program Files\Git\bin\bash.exe'
if (Test-Path $candidate) {
	$bash = $candidate
} else {
	$cmd = Get-Command bash -ErrorAction SilentlyContinue
	if ($cmd) { $bash = $cmd.Source }
}
if (-not $bash -or -not (Test-Path $bash)) {
	throw 'Git Bash (bash.exe) not found. Install Git for Windows, or put bash on PATH.'
}

if ($Action -notin @('status', 'credentials', 'help')) {
	$dockerCmd = Get-Command docker -ErrorAction SilentlyContinue
	if (-not $dockerCmd) {
		throw 'Docker CLI not found. Install/start Docker Desktop with Linux containers.'
	}
	& docker info *> $null
	if ($LASTEXITCODE -ne 0) {
		throw 'The Docker daemon is not running. Start Docker Desktop (Linux containers).'
	}
}

$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$arguments = @($Action)
if ($Scale) { $arguments += @('--scale', $Scale) }
if ($ShowSecrets) { $arguments += '--show-secrets' }
if ($KeepState) { $arguments += '--keep-state' }
if ($PdfMaxRows) { $arguments += @('--pdf-max-rows', $PdfMaxRows) }
if ($Rest) { $arguments += $Rest }

& $bash -c 'repo="$1"; shift; cd "$(cygpath -u "$repo")" && exec ./TestDatabase/payroll/payroll-lab.sh "$@"' _ $repo @arguments
exit $LASTEXITCODE
