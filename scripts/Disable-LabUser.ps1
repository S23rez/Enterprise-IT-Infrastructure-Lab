<#
.SYNOPSIS
    Offboards an AD user: disables account, strips security groups (including VPN/shares),
    and moves the account to OU=Disabled_Users.
#>

param(
    [Parameter(Mandatory = $true)]
    [string]$Username
)

Import-Module ActiveDirectory

$DomainDN = (Get-ADDomain).DistinguishedName
$DisabledOUDN = "OU=Disabled_Users,$DomainDN"

$User = Get-ADUser -Identity $Username -ErrorAction Stop

# Strip all non-primary group memberships (revokes file shares & VPN immediately)
$Groups = Get-ADPrincipalGroupMembership -Identity $Username | Where-Object { $_.Name -ne "Domain Users" }
foreach ($Group in $Groups) {
    Remove-ADGroupMember -Identity $Group -Members $Username -Confirm:$false
    Write-Host "[-] Removed $Username from $($Group.Name)" -ForegroundColor Yellow
}

# Disable account, stamp description, and move to Disabled_Users OU
$Stamp = Get-Date -Format "yyyy-MM-dd HH:mm"
Set-ADUser -Identity $Username -Enabled $false -Description "Offboarded via CLI on $Stamp"
Move-ADObject -Identity $User.DistinguishedName -TargetPath $DisabledOUDN

Write-Host "[!] Offboarding complete for '$Username' -> Moved to $DisabledOUDN" -ForegroundColor Red
