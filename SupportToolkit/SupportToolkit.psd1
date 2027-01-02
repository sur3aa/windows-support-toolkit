@{
    RootModule        = 'SupportToolkit.psm1'
    ModuleVersion     = '1.2.0'
    GUID              = '6d0a6c0e-6a0f-4a55-9b57-3f1b7f0c2e11'
    Author            = 'Malik Nakoa'
    Description       = 'Read-only checks for common Windows support tickets.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Get-PCHealth', 'Test-NetworkPath', 'Get-InactiveAccount', 'Get-HiddenStream', 'New-TicketNote')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
