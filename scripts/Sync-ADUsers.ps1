<#
.SYNOPSIS
    Idempotent Active Directory user, OU, and AGDLP group provisioning script for lab.local.

.DESCRIPTION
    Reads a declarative CSV (users.csv), ensures Department OUs and AGDLP groups
    (GG_<Department> nested in DL_<Department>Modifier) exist, creates or updates
    AD user accounts, and enforces least-privilege VPN membership via GG_VPN_Users.
#>

param(
    [string]$CsvPath = (Join-Path $PSScriptRoot "users.csv"),
    [string]$DefaultPasswordPlain = "LabUser2026!"
)

Import-Module ActiveDirectory

$Domain = Get-ADDomain
$DomainDN = $Domain.DistinguishedName
$DnsRoot = $Domain.DNSRoot
$DefaultPassword = ConvertTo-SecureString $DefaultPasswordPlain -AsPlainText -Force

function Ensure-OU {
    param([string]$Name, [string]$ParentDN)
    $existing = Get-ADOrganizationalUnit -Filter "Name -eq '$Name'" -SearchBase $ParentDN -SearchScope OneLevel -ErrorAction SilentlyContinue
    if (-not $existing) {
        New-ADOrganizationalUnit -Name $Name -Path $ParentDN -ProtectedFromAccidentalDeletion $true
        Write-Host "[+] Created OU: OU=$Name,$ParentDN" -ForegroundColor Green
    }
    return "OU=$Name,$ParentDN"
}

function Ensure-SecurityGroup {
    param([string]$Name, [string]$Scope, [string]$Path)
    $group = Get-ADGroup -Filter "SamAccountName -eq '$Name'" -ErrorAction SilentlyContinue
    if (-not $group) {
        $group = New-ADGroup -Name $Name -SamAccountName $Name -GroupCategory Security -GroupScope $Scope -Path $Path
        Write-Host "[+] Created $Scope Group: $Name" -ForegroundColor Green
    }
    return $group
}

function Ensure-GroupMembership {
    param([string]$GroupSam, [string]$MemberSam)
    $currentMembers = Get-ADGroupMember -Identity $GroupSam -ErrorAction SilentlyContinue | Select-Object -ExpandProperty SamAccountName
    if ($currentMembers -notcontains $MemberSam) {
        Add-ADGroupMember -Identity $GroupSam -Members $MemberSam
        Write-Host "    [->] Added '$MemberSam' to '$GroupSam'" -ForegroundColor Cyan
    }
}

# 1. Ensure core structural OUs and VPN authorization group exist
$DeptRootDN = Ensure-OU -Name "Departments" -ParentDN $DomainDN
$GroupsOUDN = Ensure-OU -Name "Groups" -ParentDN $DomainDN
$null       = Ensure-OU -Name "Disabled_Users" -ParentDN $DomainDN
$null       = Ensure-SecurityGroup -Name "GG_VPN_Users" -Scope "Global" -Path $GroupsOUDN

# 2. Process CSV records
if (-not (Test-Path $CsvPath)) {
    throw "CSV file not found at: $CsvPath"
}

$Users = Import-Csv -Path $CsvPath
$Summary = @()

foreach ($Row in $Users) {
    $sam  = $Row.SamAccountName.Trim()
    $dept = $Row.Department.Trim()

    # Ensure Department OU and AGDLP groups (Global -> Domain Local)
    $deptOUDN = Ensure-OU -Name $dept -ParentDN $DeptRootDN
    $ggName   = "GG_$dept"
    $dlName   = "DL_${dept}Modifier"

    $null = Ensure-SecurityGroup -Name $ggName -Scope "Global" -Path $GroupsOUDN
    $null = Ensure-SecurityGroup -Name $dlName -Scope "DomainLocal" -Path $GroupsOUDN
    Ensure-GroupMembership -GroupSam $dlName -MemberSam $ggName

    # Create or verify AD User
    $adUser = Get-ADUser -Filter "SamAccountName -eq '$sam'" -ErrorAction SilentlyContinue
    if (-not $adUser) {
        New-ADUser `
            -Name "$($Row.FirstName) $($Row.LastName)" `
            -GivenName $Row.FirstName `
            -Surname $Row.LastName `
            -SamAccountName $sam `
            -UserPrincipalName "$sam@$DnsRoot" `
            -EmailAddress "$sam@$DnsRoot" `
            -Department $dept `
            -Title $Row.Title `
            -Path $deptOUDN `
            -AccountPassword $DefaultPassword `
            -ChangePasswordAtLogon $true `
            -Enabled $true
        Write-Host "[+] Created User: $sam ($dept)" -ForegroundColor Green
        $action = "Created"
    } else {
        Set-ADUser -Identity $sam -Department $dept -Title $Row.Title -EmailAddress "$sam@$DnsRoot"
        Write-Host "[=] Verified/Updated User: $sam" -ForegroundColor Yellow
        $action = "Updated"
    }

    # Assign department Global Group
    Ensure-GroupMembership -GroupSam $ggName -MemberSam $sam

    # Enforce VPN access group membership
    if ($Row.VPNAllowed -eq "True") {
        Ensure-GroupMembership -GroupSam "GG_VPN_Users" -MemberSam $sam
    } else {
        $vpnMembers = Get-ADGroupMember -Identity "GG_VPN_Users" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty SamAccountName
        if ($vpnMembers -contains $sam) {
            Remove-ADGroupMember -Identity "GG_VPN_Users" -Members $sam -Confirm:$false
            Write-Host "    [x] Removed '$sam' from 'GG_VPN_Users'" -ForegroundColor Magenta
        }
    }

    $Summary += [PSCustomObject]@{
        User       = $sam
        Department = $dept
        GlobalGrp  = $ggName
        DomainLoc  = $dlName
        VPNAllowed = $Row.VPNAllowed
        Status     = $action
    }
}

Write-Host "`n=== Provisioning Summary ===" -ForegroundColor White
$Summary | Format-Table -AutoSize
