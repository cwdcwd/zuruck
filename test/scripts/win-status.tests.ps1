# Tests Get-ZuruckRepoSize (scripts/win/zuruck.psm1) on PowerShell 7 for Linux.
# The aws CLI is replaced inside the module scope; run via run-windows-report.sh.
$ErrorActionPreference = 'Stop'
$m = Import-Module /w/zuruck.psm1 -Force -PassThru
$script:fail = 0
function check($d, $c) { if ($c) { "ok   - $d" } else { "FAIL - $d"; $script:fail++ } }

# Fake aws: records its arguments, prints $global:awsOut, exits with $global:awsRc.
& $m { function script:aws { $global:awsArgs = $args; $global:LASTEXITCODE = $global:awsRc; $global:awsOut } }
function setAws($out, $rc = 0) { $global:awsOut = $out; $global:awsRc = $rc }

$repo = 's3:s3.us-west-2.amazonaws.com/zuruck-backup-1-us-west-2/fenster02'

setAws @("STANDARD`t100", "GLACIER`t200", "DEEP_ARCHIVE`t400", "STANDARD_IA`t50")
$s = Get-ZuruckRepoSize -Repository $repo -Region 'us-east-1'
check 'sums every row'         ($s.ObjectCount -eq 4 -and $s.StoredBytes -eq 750)
check 'splits hot vs cold'     ($s.HotBytes -eq 150 -and $s.ColdBytes -eq 600)
$a = $global:awsArgs -join ' '
check 'lists the client prefix' ($a -match '--bucket zuruck-backup-1-us-west-2 ' -and $a -match '--prefix fenster02/ ')
check 'region from endpoint'   ($a -match '--region us-west-2 ')

setAws @("GLACIER`t7")
$s = Get-ZuruckRepoSize -Repository "$repo/" -Region 'us-west-2'
check 'single row + trailing slash' ($s.ObjectCount -eq 1 -and $s.ColdBytes -eq 7 -and ($global:awsArgs -join ' ') -match '--prefix fenster02/ ')

setAws 'None'
$s = Get-ZuruckRepoSize -Repository $repo
check 'empty prefix is zero'   ($s.ObjectCount -eq 0 -and $s.StoredBytes -eq 0)

setAws $null 255
check 'aws failure -> null'    ($null -eq (Get-ZuruckRepoSize -Repository $repo))

setAws @("STANDARD`t1")
check 'non-canonical url -> null' ($null -eq (Get-ZuruckRepoSize -Repository 's3:s3.us-west-2.amazonaws.com/bucket-only'))

setAws @("", "   ", "STANDARD", "GLACIER`tabc", "STANDARD`t99999999999999999999999", "a b c", "GLACIER`t5")
$s = Get-ZuruckRepoSize -Repository $repo
check 'skips blank/one-column/non-numeric/overflow rows' ($s.ObjectCount -eq 1 -and $s.ColdBytes -eq 5 -and $s.HotBytes -eq 0)

check 'repo size json is null when unknown' (([pscustomobject]@{ stored_bytes = $null; object_count = $null } | ConvertTo-Json -Compress) -eq '{"stored_bytes":null,"object_count":null}')

# No aws on PATH (the container has none): a fresh import drops the fake.
Import-Module /w/zuruck.psm1 -Force
check 'container has no aws'   ($null -eq (Get-Command aws -ErrorAction SilentlyContinue))
check 'aws missing -> null'    ($null -eq (Get-ZuruckRepoSize -Repository $repo))

"failed: $script:fail"
exit $script:fail
