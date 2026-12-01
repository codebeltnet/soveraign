# Soveraign default PowerShell 7 profile

$identityEnv = Join-Path $HOME '.config/soveraign/identity.env'
if (Test-Path -LiteralPath $identityEnv) {
    foreach ($line in Get-Content -LiteralPath $identityEnv) {
        if ($line -match '^([A-Z0-9_]+)=(.*)$') {
            $name = $Matches[1]
            $value = $Matches[2].Trim("'", '"')
            [System.Environment]::SetEnvironmentVariable($name, $value, 'Process')
        }
    }
}

$env:EDITOR = 'nvim'
$env:VISUAL = 'nvim'

if (Get-Command starship -ErrorAction SilentlyContinue) {
    Invoke-Expression (& starship init powershell)
}
