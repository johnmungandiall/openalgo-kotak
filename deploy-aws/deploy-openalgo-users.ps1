#requires -Version 5.1
<#
.SYNOPSIS
    Deploy N isolated OpenAlgo EC2 instances (one per user), each with its own Elastic IP.

.DESCRIPTION
    - Packages the LOCAL fixed OpenAlgo source (Flattrade patches), excluding secrets/VCS/venv
    - Uploads it to a private S3 bucket
    - Creates an IAM instance profile with read-only access to that bucket
    - Creates a VPC + subnet + internet gateway if the region has none (self-provisioning)
    - Launches one Debian 13 EC2 instance per user, bootstrap via UserData
    - Allocates and associates an Elastic IP per instance -> each user's OWN static IP
    - Prints summary: user -> Elastic IP -> URL -> key pair path

.PARAMETER UserCount
    Number of users/instances to provision (1-20).

.PARAMETER InstanceType
    EC2 instance type (default t4g.small; OpenAlgo needs >=2GB RAM).

.PARAMETER Region
    AWS region (default ap-southeast-2).

.PARAMETER RepoPath
    Path to the fixed repository root (default: this machine's download).

.PARAMETER KeyDir
    Folder where per-user .pem key pairs are saved.

.EXAMPLE
    .\deploy-openalgo-users.ps1 -UserCount 3 -Region ap-southeast-2
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateRange(1, 20)]
    [int]$UserCount,

    [string]$InstanceType = 't4g.small',

    [string]$Region = 'ap-southeast-2',

    [string]$RepoPath = 'C:\Users\John\Downloads\qwantonomous-flattrade-fix-1.0.3\qwantonomous-flattrade-fix-1.0.3',

    [string]$KeyDir = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$PSDir = Split-Path -Parent $PSCommandPath
if (-not $KeyDir) { $KeyDir = Join-Path $PSDir 'keys' }

function Invoke-Aws {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$AwsArgs)
    # Native stderr (progress/warnings) must NOT throw under EAP=Stop.
    # Only the exit code decides success.
    $ErrorActionPreference = 'Continue'
    $output = & aws @AwsArgs 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "aws $($AwsArgs -join ' ') failed: $($output -join ' ')"
    }
    return ($output -join "`n")
}

function New-RandomSuffix {
    $digits = 48..57
    $letters = 97..122
    $pool = $digits + $letters
    $picked = $pool | Get-Random -Count 8
    return -join ($picked | ForEach-Object { [char]$_ })
}

function Get-CallerIp {
    try {
        return (Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 'https://checkip.amazonaws.com').Content.Trim()
    }
    catch {
        return $null
    }
}

# PowerShell 5.1 strips embedded quotes from inline JSON args passed to native
# commands, mangling the JSON. Write the JSON to a temp file and pass
# file://<path> instead - the AWS CLI reads JSON bodies from such files.
function Write-JsonFile {
    param([string]$Name, [string]$Json)
    $p = Join-Path $env:TEMP ("{0}-{1}.json" -f $Name, [guid]::NewGuid().ToString('N').Substring(0, 8))
    Set-Content -Path $p -Value $Json -Encoding Ascii
    return "file://$p"
}

# ---------------------------------------------------------------- preflight
if (-not (Get-Command aws -ErrorAction SilentlyContinue)) {
    throw "AWS CLI not found. Install it first: https://aws.amazon.com/cli/"
}
Write-Host "Verifying AWS credentials..." -ForegroundColor Cyan
Invoke-Aws sts get-caller-identity | Out-Null
if (-not (Test-Path $RepoPath)) { throw "Repo path not found: $RepoPath" }
if (-not (Get-Command tar -ErrorAction SilentlyContinue)) {
    throw "tar.exe not found (required to package the source)."
}
New-Item -ItemType Directory -Force -Path $KeyDir | Out-Null

$Suffix = New-RandomSuffix
# Deterministic bucket name: the IAM s3-read policy is created once and reused
# across runs, so the bucket must be stable for the policy to keep matching.
$Bucket = ("openalgo-deploy-{0}" -f $Region.ToLower())

# ---------------------------------------------------------------- 1. package source
Write-Host "Packaging fixed source (secrets/VCS/venv excluded)..." -ForegroundColor Cyan
$TarFile = Join-Path $env:TEMP ("openalgo-{0}.tar.gz" -f $Suffix)
$Excludes = @(
    '.git', '.venv', '__pycache__', '.pytest_cache', '.history',
    'node_modules', 'cache', 'include', 'Lib', 'Scripts', 'site-packages',
    'db', 'keys', 'log', 'tmp', 'install/logs', 'deploy-aws',
    '.env', '.env.bak', 'kotak.env', '*.pem',
    '*.db', '*.db-shm', '*.db-wal', '*.duckdb', '*.log'
)
$ExcludeArgs = $Excludes | ForEach-Object { "--exclude=$_" }
& tar -czf $TarFile -C $RepoPath @ExcludeArgs . | Out-Null
if ($LASTEXITCODE -ne 0) { throw "tar packaging failed" }

# ---------------------------------------------------------------- 2. S3 bucket
Write-Host ("Creating S3 bucket {0} ..." -f $Bucket) -ForegroundColor Cyan
try {
    Invoke-Aws s3api create-bucket --bucket $Bucket --region $Region --create-bucket-configuration LocationConstraint=$Region | Out-Null
}
catch {
    if ($_ -notmatch 'BucketAlreadyOwnedByYou') { throw }
}
$PabJson = '{"BlockPublicAcls":true,"IgnorePublicAcls":true,"BlockPublicPolicy":true,"RestrictPublicBuckets":true}'
$PabFile = Write-JsonFile 'pab' $PabJson
Invoke-Aws s3api put-public-access-block --bucket $Bucket --public-access-block-configuration $PabFile | Out-Null
$ZipKey = 'openalgo-source.tar.gz'
Invoke-Aws s3 cp $TarFile ("s3://{0}/{1}" -f $Bucket, $ZipKey) | Out-Null

# ---------------------------------------------------------------- 3. IAM role / instance profile
Write-Host "Creating IAM role + instance profile..." -ForegroundColor Cyan
$RoleName = 'openalgo-deploy-role'
$ProfileName = 'openalgo-deploy-profile'
$PolicyName = 'openalgo-deploy-s3-read'

try {
    Invoke-Aws iam get-role --role-name $RoleName | Out-Null
    Write-Host "  role exists, reusing" -ForegroundColor Yellow
}
catch {
    $TrustPolicy = @'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}
'@
    $TrustFile = Write-JsonFile 'trust' $TrustPolicy
    Invoke-Aws iam create-role --role-name $RoleName --assume-role-policy-document $TrustFile | Out-Null
}

$PolicyArn = Invoke-Aws iam list-policies --scope Local --query ("Policies[?PolicyName=='{0}'].Arn" -f $PolicyName) --output text
if (-not $PolicyArn) {
    $PolicyDoc = @'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":"s3:GetObject","Resource":"arn:aws:s3:::__BUCKET__/*"}]}
'@
    $PolicyDoc = $PolicyDoc.Replace('__BUCKET__', $Bucket)
    $PolicyDocFile = Write-JsonFile 'policy' $PolicyDoc
    Invoke-Aws iam create-policy --policy-name $PolicyName --policy-document $PolicyDocFile | Out-Null
    $PolicyArn = Invoke-Aws iam list-policies --scope Local --query ("Policies[?PolicyName=='{0}'].Arn" -f $PolicyName) --output text
}
Invoke-Aws iam attach-role-policy --role-name $RoleName --policy-arn $PolicyArn | Out-Null

try {
    Invoke-Aws iam get-instance-profile --instance-profile-name $ProfileName | Out-Null
    Write-Host "  instance profile exists, reusing" -ForegroundColor Yellow
}
catch {
    Invoke-Aws iam create-instance-profile --instance-profile-name $ProfileName | Out-Null
    Invoke-Aws iam add-role-to-instance-profile --instance-profile-name $ProfileName --role-name $RoleName | Out-Null
}

# ---------------------------------------------------------------- 4. VPC network + security group
Write-Host "Preparing VPC network + security group..." -ForegroundColor Cyan
$SgName = 'openalgo-deploy'
$SgId = $null

# Ensure a VPC exists (this account has no default VPC in ap-southeast-2).
$VpcId = Invoke-Aws ec2 describe-vpcs --filters "Name=isDefault,Values=true" --query 'Vpcs[0].VpcId' --output text
if (-not $VpcId -or $VpcId -eq 'None') {
    $VpcId = Invoke-Aws ec2 create-vpc --cidr-block 10.0.0.0/16 --query 'Vpc.VpcId' --output text
    Invoke-Aws ec2 create-tags --resources $VpcId --tags "Key=Name,Value=openalgo-deploy-vpc" | Out-Null
    Write-Host "  created VPC $VpcId" -ForegroundColor Yellow
}
$IgwId = Invoke-Aws ec2 describe-internet-gateways --filters ("Name=attachment.vpc-id,Values={0}" -f $VpcId) --query 'InternetGateways[0].InternetGatewayId' --output text
if (-not $IgwId -or $IgwId -eq 'None') {
    $IgwId = Invoke-Aws ec2 create-internet-gateway --query 'InternetGateway.InternetGatewayId' --output text
    Invoke-Aws ec2 attach-internet-gateway --internet-gateway-id $IgwId --vpc-id $VpcId | Out-Null
    Write-Host "  created Internet Gateway $IgwId" -ForegroundColor Yellow
}
$SubnetId = Invoke-Aws ec2 describe-subnets --filters ("Name=vpc-id,Values={0}" -f $VpcId) --query 'Subnets[0].SubnetId' --output text
if (-not $SubnetId -or $SubnetId -eq 'None') {
    $SubnetId = Invoke-Aws ec2 create-subnet --vpc-id $VpcId --cidr-block 10.0.0.0/24 --query 'Subnet.SubnetId' --output text
    Invoke-Aws ec2 modify-subnet-attribute --subnet-id $SubnetId --map-public-ip-on-launch | Out-Null
    $RtId = Invoke-Aws ec2 create-route-table --vpc-id $VpcId --query 'RouteTable.RouteTableId' --output text
    Invoke-Aws ec2 create-route --route-table-id $RtId --destination-cidr-block 0.0.0.0/0 --gateway-id $IgwId | Out-Null
    Invoke-Aws ec2 associate-route-table --route-table-id $RtId --subnet-id $SubnetId | Out-Null
    Write-Host "  created subnet $SubnetId" -ForegroundColor Yellow
}
$Existing = Invoke-Aws ec2 describe-security-groups --filters ("Name=vpc-id,Values={0}" -f $VpcId) ("Name=group-name,Values={0}" -f $SgName) --query 'SecurityGroups[0].GroupId' --output text
if ($Existing -and $Existing -ne 'None') { $SgId = $Existing }
if (-not $SgId) {
    $SgId = Invoke-Aws ec2 create-security-group --group-name $SgName --description "OpenAlgo per-user instances (HTTP 5000 + SSH)" --vpc-id $VpcId --query 'GroupId' --output text
    $CallerIp = Get-CallerIp
    $SshCidr = if ($CallerIp) { ("{0}/32" -f $CallerIp) } else { '0.0.0.0/0' }
    $IpPermissions = @'
[{"IpProtocol":"tcp","FromPort":5000,"ToPort":5000,"IpRanges":[{"CidrIp":"0.0.0.0/0"}]},{"IpProtocol":"tcp","FromPort":22,"ToPort":22,"IpRanges":[{"CidrIp":"__SSH_CIDR__"}]}]
'@
    $IpPermissions = $IpPermissions.Replace('__SSH_CIDR__', $SshCidr)
    $IngressFile = Write-JsonFile 'ingress' $IpPermissions
    Invoke-Aws ec2 authorize-security-group-ingress --group-id $SgId --ip-permissions $IngressFile | Out-Null
    Write-Host ("  SSH allowed from {0}" -f $SshCidr) -ForegroundColor Yellow
}

# ---------------------------------------------------------------- 5. latest Debian 13 AMI (arch follows instance type)
$Arch = if ($InstanceType -match '^(t4g|a1|c6g|m6g|r6g)') { 'arm64' } else { 'x86_64' }
Write-Host ("Resolving latest Debian 13 {0} AMI..." -f $Arch) -ForegroundColor Cyan
$AmiId = Invoke-Aws ec2 describe-images --owners 136693071363 `
    --filters "Name=architecture,Values=$Arch" "Name=name,Values=debian-13-*" "Name=state,Values=available" `
    --query 'sort_by(Images, &CreationDate)[-1].ImageId' --output text
if (-not $AmiId -or $AmiId -eq 'None') { throw "Could not resolve a Debian 13 AMI" }

# ---------------------------------------------------------------- 6. user-data
$UserDataTemplate = (Get-Content (Join-Path $PSDir 'userdata.sh.template') -Raw).Replace("`r`n", "`n")
$UserData = $UserDataTemplate.Replace('__BUCKET__', $Bucket).Replace('__KEY__', $ZipKey)
$UserDataFile = Join-Path $env:TEMP ("openalgo-userdata-{0}.sh" -f $Suffix)
# LF line endings + no BOM: a shebang with CRLF would break on Linux and the
# bootstrap would silently never run.
[System.IO.File]::WriteAllText($UserDataFile, $UserData, (New-Object System.Text.UTF8Encoding($false)))

# ---------------------------------------------------------------- 7. per-user instances + Elastic IPs
$Summary = @()
for ($i = 1; $i -le $UserCount; $i++) {
    $User = ("openalgo-user-{0}" -f $i)
    Write-Host ("Provisioning {0} ..." -f $User) -ForegroundColor Cyan

    # key pair
    $Pem = Join-Path $KeyDir ("{0}.pem" -f $User)
    if (-not (Test-Path $Pem)) {
        $KeyMaterial = Invoke-Aws ec2 create-key-pair --key-name $User --query 'KeyMaterial' --output text
        Set-Content -Path $Pem -Value $KeyMaterial -Encoding Ascii -NoNewline
        $Pem = (Resolve-Path $Pem).Path
        # secure the private key (Windows ACL)
        icacls $Pem /inheritance:r /grant:r ("{0}:(R)" -f $env:USERNAME) | Out-Null
    }

    # instance
    $BlockMappings = '[{"DeviceName":"/dev/xvda","Ebs":{"VolumeSize":20,"VolumeType":"gp3"}}]'
    $BdmFile = Write-JsonFile 'bdm' $BlockMappings
    $TagSpec = 'ResourceType=instance,Tags=[{Key=Name,Value=__USER__},{Key=openalgo-auto-stop,Value=true}]'
    $TagSpec = $TagSpec.Replace('__USER__', $User)
    $InstanceJson = Invoke-Aws ec2 run-instances `
        --image-id $AmiId `
        --instance-type $InstanceType `
        --key-name $User `
        --security-group-ids $SgId `
        --subnet-id $SubnetId `
        --iam-instance-profile Name=$ProfileName `
        --block-device-mappings $BdmFile `
        --user-data ("file://{0}" -f $UserDataFile) `
        --tag-specifications $TagSpec
    $InstanceId = ($InstanceJson | ConvertFrom-Json).Instances[0].InstanceId

    # elastic IP
    $AllocId = Invoke-Aws ec2 allocate-address --domain vpc --query 'AllocationId' --output text
    Invoke-Aws ec2 associate-address --allocation-id $AllocId --instance-id $InstanceId | Out-Null
    Invoke-Aws ec2 create-tags --resources $AllocId --tags ("Key=Name,Value={0}-EIP" -f $User) | Out-Null
    $Eip = Invoke-Aws ec2 describe-addresses --allocation-ids $AllocId --query 'Addresses[0].PublicIp' --output text

    # wait for running
    Invoke-Aws ec2 wait instance-running --instance-ids $InstanceId

    $Summary += [PSCustomObject]@{
        User      = $User
        InstanceId = $InstanceId
        StaticIP  = $Eip
        URL       = ("http://{0}:5000" -f $Eip)
        KeyPair   = $Pem
    }
}

# ---------------------------------------------------------------- 8. auto start/stop scheduler (market hours)
Write-Host "Creating market-hours scheduler (09:00-21:20 IST, Mon-Fri) -" -ForegroundColor Cyan
$SchedRole = 'openalgo-scheduler-role'
$SchedFn = 'openalgo-instance-scheduler'
try {
    Invoke-Aws iam get-role --role-name $SchedRole | Out-Null
}
catch {
    $TrustPolicy = @'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}
'@
    $TrustFile = Write-JsonFile 'schedtrust' $TrustPolicy
    Invoke-Aws iam create-role --role-name $SchedRole --assume-role-policy-document $TrustFile | Out-Null
}
$SchedPolicyDoc = @'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["ec2:StartInstances","ec2:StopInstances","ec2:DescribeInstances"],"Resource":"*"},{"Effect":"Allow","Action":["logs:CreateLogGroup","logs:CreateLogStream","logs:PutLogEvents"],"Resource":"*"}]}
'@
$SchedPolicyFile = Write-JsonFile 'schedpolicy' $SchedPolicyDoc
Invoke-Aws iam put-role-policy --role-name $SchedRole --policy-name openalgo-scheduler-policy --policy-document $SchedPolicyFile | Out-Null
$SchedRoleArn = Invoke-Aws iam get-role --role-name $SchedRole --query 'Role.Arn' --output text

$LambdaPy = Join-Path $PSDir 'lambda_openalgo_scheduler.py'
$LambdaZip = Join-Path $env:TEMP ("openalgo-scheduler-{0}.zip" -f $Suffix)
Compress-Archive -Path $LambdaPy -DestinationPath $LambdaZip -Force
$SchedFnArn = $null
try {
    Invoke-Aws lambda get-function --function-name $SchedFn | Out-Null
    Write-Host "  scheduler lambda exists, updating code" -ForegroundColor Yellow
    Invoke-Aws lambda update-function-code --function-name $SchedFn --zip-file ("fileb://{0}" -f $LambdaZip) | Out-Null
}
catch {
    Invoke-Aws lambda create-function --function-name $SchedFn --runtime python3.12 --role $SchedRoleArn --handler lambda_openalgo_scheduler.lambda_handler --zip-file ("fileb://{0}" -f $LambdaZip) | Out-Null
}
$SchedFnArn = Invoke-Aws lambda get-function --function-name $SchedFn --query 'Configuration.FunctionArn' --output text

# Start: 03:28 UTC = 08:58 IST (2 min before 09:00). Stop: 15:50 UTC = 21:20 IST (9:20 PM).
foreach ($rule in @(@{Name='openalgo-start-market';Schedule='cron(28 3 ? * MON-FRI *)'}, @{Name='openalgo-stop-market';Schedule='cron(50 15 ? * MON-FRI *)'})) {
    try {
        Invoke-Aws events describe-rule --name $rule.Name | Out-Null
    }
    catch {
        Invoke-Aws events put-rule --name $rule.Name --schedule-expression $rule.Schedule --description ("OpenAlgo market-hours auto {0}" -f $rule.Name) | Out-Null
    }
    $RuleArn = Invoke-Aws events describe-rule --name $rule.Name --query 'RuleArn' --output text
    try {
        Invoke-Aws lambda add-permission --function-name $SchedFn --statement-id $rule.Name --action 'lambda:InvokeFunction' --principal events.amazonaws.com --source-arn $RuleArn | Out-Null
    }
    catch {
        # permission already exists - fine
    }
    $TargetJson = '[{"Id":"__NAME__-t","Arn":"__ARN__"}]'
    $TargetJson = $TargetJson.Replace('__NAME__', $rule.Name).Replace('__ARN__', $SchedFnArn)
    $TargetsFile = Write-JsonFile 'targets' $TargetJson
    Invoke-Aws events put-targets --rule $rule.Name --targets $TargetsFile | Out-Null
}
Write-Host "  scheduler ready: start 09:00 IST / stop 21:20 IST (Mon-Fri)" -ForegroundColor Green

# ---------------------------------------------------------------- summary
Write-Host ""
Write-Host "================================================================" -ForegroundColor Green
Write-Host (" DEPLOYMENT COMPLETE - {0} user(s)" -f $UserCount) -ForegroundColor Green
Write-Host "================================================================" -ForegroundColor Green
$Summary | Format-Table User, StaticIP, URL, InstanceId, KeyPair -AutoSize
Write-Host "Bootstrap runs on each instance (5-10 min). URL responds when ready." -ForegroundColor Yellow
Write-Host "Each user must register their StaticIP column value with Flattrade to generate their API key/secret." -ForegroundColor Yellow
Write-Host "Instances auto-start 09:00 IST and auto-stop 21:20 IST (Mon-Fri) to cut cost." -ForegroundColor Yellow
