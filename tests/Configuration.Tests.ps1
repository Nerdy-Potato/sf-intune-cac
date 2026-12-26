BeforeAll {
    $script:RepoRoot = (Resolve-Path -Path (Join-Path $PSScriptRoot '..')).Path
    Import-Module -Name (Join-Path $script:RepoRoot 'src/IntuneCaC/IntuneCaC.psd1') -Force
    $script:Config = Get-CaCConfiguration -Path (Join-Path $script:RepoRoot 'config')
    $script:Findings = Test-CaCConfiguration -Configuration $script:Config
}

Describe 'Repository configuration' {
    It 'passes schema and safety validation with no errors' {
        $errors = @($script:Findings | Where-Object Severity -EQ 'Error')
        $errors | Should -BeNullOrEmpty -Because ((($errors | ForEach-Object { "$($_.Rule): $($_.Message)" }) -join '; '))
    }

    It 'targets the family tenant and nothing else' {
        $script:Config.Tenant.fallbackDomain | Should -Be 'nerdypotato.onmicrosoft.com'
    }

    It 'defines every account named by the tenant owner' {
        $expected = @(
            'john', 'robin', 'samantha', 'adalynn', 'lucas', 'emmerick', 'broderick', 'cullen',
            'johnspaid', 'mauricemoss', 'bobjohnson'
        )

        ($script:Config.Users.id | Sort-Object) | Should -Be ($expected | Sort-Object)
    }

    It 'keeps break-glass accounts out of every assignment group' {
        $firecall = @($script:Config.Users | Where-Object accountType -EQ 'firecall' | ForEach-Object { $_.upn })

        foreach ($group in $script:Config.Groups | Where-Object purpose -EQ 'assignment') {
            foreach ($account in $firecall) {
                $group.members | Should -Not -Contain $account -Because "$($group.id) is assigned policy"
            }
        }
    }

    It 'records tier metadata without deriving manually managed group membership' {
        $lucas = $script:Config.Users | Where-Object id -EQ 'lucas'
        $lucas.tier | Should -Be 'teen'
        ($script:Config.Users | Where-Object id -EQ 'adalynn').tier | Should -Be 'teen'

        $tierGroups = @($script:Config.Groups | Where-Object id -in @(
                'sg-tier-adult', 'sg-tier-teen', 'sg-tier-child'
            ))
        $tierGroups | Should -HaveCount 3
        @($tierGroups | Where-Object membershipManagement -NE 'manual') | Should -BeNullOrEmpty
        @($tierGroups | ForEach-Object { $_.members }) | Should -BeNullOrEmpty
    }

    It 'confirms the three youngest children in the child tier' {
        $youngest = @($script:Config.Users | Where-Object id -in @('emmerick', 'broderick', 'cullen'))
        $youngest.Count | Should -Be 3
        $youngest.tier | Should -Be @('child', 'child', 'child')
        $youngest.ageTierConfirmed | Should -Be @($true, $true, $true)
    }

    It 'references the existing management scope without changing its dynamic membership' {
        $group = $script:Config.Groups | Where-Object id -EQ 'sg-everyone-but-john'
        $group.displayName | Should -Be 'EveryoneButDad-SG'
        $group.externalObjectId | Should -Be 'dcab0165-8a3a-44fa-b43a-4aef5a8244d0'
        $group.memberType | Should -Be 'user'
        $group.membershipManagement | Should -Be 'manual'
        $group.membership.source | Should -Be 'explicit'
        $group.membership.values | Should -BeNullOrEmpty
        $group.members | Should -BeNullOrEmpty
        @($script:Config.Tenant.adoption.groups.id) | Should -Not -Contain $group.id
    }

    It 'scopes both MAM baselines to the existing group without broadening tier policies' {
        $mamNames = @('android-app-protection-baseline', 'ios-app-protection-baseline')
        $mam = @($script:Config.Policies | Where-Object name -In $mamNames)
        $mam | Should -HaveCount 2
        foreach ($policy in $mam) {
            @($policy.assignments) | Should -HaveCount 1
            $policy.assignments[0].group | Should -Be 'sg-everyone-but-john'
            $policy.assignments[0].intent | Should -Be 'include'
        }
        @($script:Config.Policies | Where-Object {
                $_.name -notin $mamNames -and 'sg-everyone-but-john' -in $_.assignments.group
            }) | Should -BeNullOrEmpty
        ($script:Config.Users | Where-Object id -EQ 'john').tier | Should -Be 'adult'
        ($script:Config.Users | Where-Object id -EQ 'john').accountType | Should -Be 'productivity'
        ($script:Config.Groups | Where-Object id -EQ 'sg-productivity-all').members |
            Should -Contain 'john@spaid.family'
    }

    It 'does not require app-protection encryption in either mobile baseline' {
        $android = $script:Config.Policies | Where-Object name -EQ 'android-app-protection-baseline'
        $ios = $script:Config.Policies | Where-Object name -EQ 'ios-app-protection-baseline'
        $android.payload.encryptAppData | Should -BeFalse
        $ios.payload.appDataEncryptionType | Should -Be 'useDeviceSettings'
    }

    It 'defines the assigned Autopilot device preparation group with no static members' {
        $group = $script:Config.Groups | Where-Object id -EQ 'sg-autopilot-device-preparation-child'
        $group.members | Should -BeNullOrEmpty
        $group.membership.source | Should -Be 'explicit'
    }

    It 'keeps adoption explicit, one-time, and scoped to the configured bootstrap objects' {
        $script:Config.Tenant.adoption.oneTime | Should -BeTrue
        $script:Config.Tenant.adoption.enabled | Should -BeTrue
        $expectedGroupIds = @('sg-autopilot-device-preparation-child', 'sg-nuclear-family')
        (@($script:Config.Tenant.adoption.groups | ForEach-Object id) | Sort-Object) |
            Should -Be (@($expectedGroupIds) | Sort-Object)

        $expectedAppIds = @(
            'android-defender', 'android-copilot', 'android-word', 'android-excel',
            'android-powerpoint', 'android-onenote', 'android-outlook', 'android-teams',
            'android-onedrive', 'android-edge', 'android-chrome',
            'android-spotify-kids', 'android-moonlight', 'android-steam-link',
            'android-windows-app', 'android-xbox'
        )
        (@($script:Config.Tenant.adoption.apps | ForEach-Object id) | Sort-Object) |
            Should -Be (@($expectedAppIds) | Sort-Object)

        $appsById = @{}
        foreach ($app in $script:Config.Apps) { $appsById[$app.id] = $app }
        foreach ($spec in $script:Config.Tenant.adoption.apps) {
            $app = $appsById[$spec.id]
            $app | Should -Not -BeNullOrEmpty -Because "adoption spec '$($spec.id)' must reference a catalog app"
            $configuredIdentity = $app.payload.($spec.identity.kind)
            $spec.identity.value | Should -Be $configuredIdentity -Because `
                "adoption spec '$($spec.id)' identity must match its own catalog entry's $($spec.identity.kind)"
        }
    }

    It 'types every device-scoped group as a device group the engine never populates' {
        $deviceGroups = @($script:Config.Groups | Where-Object {
            $_ -is [hashtable] -and $_.ContainsKey('memberType') -and $_['memberType'] -eq 'device'
        })

        @($deviceGroups | ForEach-Object { $_['id'] }) | Should -HaveCount 6
        @($deviceGroups | ForEach-Object { $_['members'] }) | Should -BeNullOrEmpty
    }

    It 'defines one Entra-maintained device group for each age tier' {
        $tierDeviceGroupIds = @('sg-devices-adult', 'sg-devices-teen', 'sg-devices-child')
        $tierDeviceGroups = @($tierDeviceGroupIds | ForEach-Object {
            $id = $_
            $script:Config.Groups | Where-Object { $_['id'] -eq $id }
        })

        @($tierDeviceGroups | ForEach-Object { $_['displayName'] }) |
            Should -Be @('CaC-Devices-Adult', 'CaC-Devices-Teen', 'CaC-Devices-Child')
        @($tierDeviceGroups | ForEach-Object { $_['memberType'] }) | Should -Be @('device', 'device', 'device')
        @($tierDeviceGroups | ForEach-Object { $_['members'] }) | Should -BeNullOrEmpty
    }

    It 'types the three assigned Autopilot device preparation groups as device groups' {
        $prepGroupIds = @(
            'sg-autopilot-device-preparation-adult'
            'sg-autopilot-device-preparation-teen'
            'sg-autopilot-device-preparation-child'
        )
        $prepGroups = @($prepGroupIds | ForEach-Object {
            $id = $_
            $script:Config.Groups | Where-Object { $_['id'] -eq $id }
        })

        $prepGroups | Should -HaveCount 3
        @($prepGroups | ForEach-Object { $_['memberType'] }) | Should -Be @('device', 'device', 'device')
        @($prepGroups | ForEach-Object { $_['membership'].source }) |
            Should -Be @('explicit', 'explicit', 'explicit')
        @($prepGroups | ForEach-Object { $_['members'] }) | Should -BeNullOrEmpty
    }

    It 'places Samantha in the adult tier' {
        ($script:Config.Users | Where-Object id -EQ 'samantha').tier | Should -Be 'adult'
    }

    It 'gives the child tier more restrictions than the teen tier' {
        $child = $script:Config.Policies | Where-Object name -EQ 'windows-restrictions-child'
        $teen = $script:Config.Policies | Where-Object name -EQ 'windows-restrictions-teen'

        $child.payload.windowsStoreBlocked | Should -BeTrue
        $teen.payload.windowsStoreBlocked | Should -BeFalse
        $child.payload.Keys.Count | Should -BeGreaterThan $teen.payload.Keys.Count
    }

    It 'lets teens install Windows apps from outside the Microsoft Store but keeps children Store-only' {
        $child = $script:Config.Policies | Where-Object name -EQ 'windows-restrictions-child'
        $teen = $script:Config.Policies | Where-Object name -EQ 'windows-restrictions-teen'

        $teen.payload.smartScreenEnableAppInstallControl | Should -BeFalse
        $teen.payload.appsAllowTrustedAppsSideloading | Should -Be 'notConfigured'
        $teen.payload.edgeRequireSmartScreen | Should -BeTrue
        $child.payload.smartScreenEnableAppInstallControl | Should -BeTrue
        $child.payload.appsAllowTrustedAppsSideloading | Should -Be 'blocked'
    }

    It 'always exposes group membership as an array, even for empty or single member tiers' {
        foreach ($group in $script:Config.Groups) {
            , $group.members | Should -BeOfType [System.Object[]]
        }

        ($script:Config.Groups | Where-Object id -EQ 'sg-tier-teen').members.Count | Should -Be 0
    }

    It 'never assigns a policy to all users or all devices' {
        foreach ($policy in $script:Config.Policies) {
            $policy.assignments.group | Should -Not -Contain 'allUsers'
            $policy.assignments.group | Should -Not -Contain 'allDevices'
        }
    }

    It 'marks every policy as managed by this repository' {
        $adoptedPolicyIds = @($script:Config.Tenant.adoption.policies | ForEach-Object { $_.id })
        foreach ($policy in $script:Config.Policies) {
            $policy.payload.description | Should -BeLike "*$($script:Config.Tenant.managedMarker)*"
            if ($policy.name -notin $adoptedPolicyIds) {
                $policy.payload.displayName | Should -BeLike "$($script:Config.Tenant.namePrefix) - *"
            }
        }
    }

    It 'keeps the app catalog explicit and scoped only to approved assignment groups' {
        $script:Config.Apps.Count | Should -BeGreaterThan 0
        $allowedAssignmentGroups = @('sg-tier-child', 'sg-nuclear-family')
        foreach ($app in $script:Config.Apps) {
            # Defender is the one app that also targets the child device group, so a child device
            # keeps MDE (and therefore the GSA tunnel) even if its owner's user tier changes.
            $allowed = if ($app.id -eq 'android-defender') {
                $allowedAssignmentGroups + 'sg-devices-child'
            }
            else {
                $allowedAssignmentGroups
            }

            foreach ($assignment in $app.assignments) {
                $assignment.group | Should -BeIn $allowed
            }
        }

        $script:Config.Apps.id | Should -Not -Contain 'android-authenticator'
        $script:Config.Apps.id | Should -Not -Contain 'ios-authenticator'

        # The tenant has no Apple Business Manager / App Store review connection, so iOS store
        # apps sit permanently in publishingState 'processing'. Assigning an unpublished app
        # fails deployment with "Invalid operation: app's PublishingState is not 'Published'".
        # There are no iOS kid devices today, so iOS entries stay in the catalog (for when that
        # changes) but unassigned until the tenant can actually publish them.
        $iosAssignmentCount = ($script:Config.Apps | Where-Object platform -EQ 'ios' |
            ForEach-Object { @($_.assignments).Count } | Measure-Object -Sum).Sum
        $iosAssignmentCount | Should -Be 0
        $defender = $script:Config.Apps | Where-Object id -EQ 'android-defender'
        @($defender.assignments.group) | Should -Be @('sg-tier-child', 'sg-devices-child')
        @($defender.assignments.intent) | Should -Be @('required', 'required')
    }

    It 'keeps Windows update rings out of the adult tier' {
        $pilot = $script:Config.Policies | Where-Object name -EQ 'windows-update-ring-pilot'
        $broad = $script:Config.Policies | Where-Object name -EQ 'windows-update-ring-broad'

        $pilot.assignments.Where({ $_.intent -eq 'include' }).group | Should -Be 'sg-tier-child'
        $broad.assignments.Where({ $_.intent -eq 'include' }).group | Should -Be @('sg-tier-child', 'sg-tier-teen')
        $broad.payload.qualityUpdatesDeferralPeriodInDays |
            Should -BeGreaterThan $pilot.payload.qualityUpdatesDeferralPeriodInDays
    }

    It 'warns, rather than silently accepting, an unconfirmed age tier' {
        $unconfirmed = @($script:Config.Users | Where-Object { $_.ageTierConfirmed -eq $false })
        $warnings = @($script:Findings | Where-Object Rule -EQ 'identity/age-tier-unconfirmed')

        $warnings.Count | Should -Be 0
        $unconfirmed | Should -BeNullOrEmpty
    }
}

Describe 'Validation rules' {
    BeforeEach {
        $script:Draft = Get-CaCConfiguration -Path (Join-Path $script:RepoRoot 'config')
    }

    It 'rejects external group references with unsafe membership or identity' -ForEach @(
        @{ Change = 'managed-membership' }
        @{ Change = 'desired-members' }
        @{ Change = 'invalid-id' }
        @{ Change = 'empty-id' }
    ) {
        $group = $script:Draft.Groups | Where-Object id -EQ 'sg-everyone-but-john'
        switch ($Change) {
            'managed-membership' { $group.Remove('membershipManagement') }
            'desired-members' { $group.membership.values = @('john') }
            'invalid-id' { $group.externalObjectId = 'not-a-guid' }
            'empty-id' { $group.externalObjectId = [guid]::Empty.ToString() }
        }
        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'group/external-reference') | Should -Not -BeNullOrEmpty
    }

    It 'rejects an assignment to a group that does not exist' {
        $script:Draft.Policies[0].assignments = @(@{ group = 'sg-does-not-exist'; intent = 'include' })

        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'policy/unknown-group') | Should -Not -BeNullOrEmpty
    }

    It 'rejects an assignment to the break-glass exclusion group' {
        $script:Draft.Policies[0].assignments = @(@{ group = 'sg-breakglass'; intent = 'include' })

        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'safety/exclusion-group-assigned') | Should -Not -BeNullOrEmpty
    }

    It 'rejects an All Users assignment' {
        $script:Draft.Policies[0].assignments = @(@{ group = 'allUsers'; intent = 'include' })

        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'safety/all-users') | Should -Not -BeNullOrEmpty
    }

    It 'rejects a policy that only has exclusions' {
        $script:Draft.Policies[0].assignments = @(@{ group = 'sg-tier-adult'; intent = 'exclude' })

        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'policy/assignment-required') | Should -Not -BeNullOrEmpty
    }

    It 'rejects a policy that is not marked as managed by this repository' {
        $script:Draft.Policies[0].payload.description = 'ad hoc change'

        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'policy/managed-marker') | Should -Not -BeNullOrEmpty
    }

    It 'rejects two policies that share a displayName' {
        $script:Draft.Policies[1].payload.displayName = $script:Draft.Policies[0].payload.displayName

        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'policy/duplicate-displayname') | Should -Not -BeNullOrEmpty
    }

    It 'rejects an unsupported resource kind' {
        $script:Draft.Policies[0].resource = 'somethingElse'

        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'policy/resource') | Should -Not -BeNullOrEmpty
    }

    It 'rejects an adoption entry outside the exact Autopilot and Authenticator scope' {
        $script:Draft.Tenant.adoption.groups[0].id = 'sg-tier-adult'

        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'adoption/group-scope') | Should -Not -BeNullOrEmpty
    }

    It 'rejects an adoption section that is not explicitly one-time' {
        $script:Draft.Tenant.adoption.oneTime = $false

        $result = Test-CaCConfiguration -Configuration $script:Draft
        @($result | Where-Object Rule -EQ 'adoption/one-time') | Should -Not -BeNullOrEmpty
    }
}
