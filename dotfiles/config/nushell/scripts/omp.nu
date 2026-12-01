def --wrapped omp [...args: string] {
    let config_home = ($env.XDG_CONFIG_HOME? | default -e '~/.config' | path expand)
    let config = ($config_home | path join 'credentials' '1password.json')
    let credentials = if ($config | path exists) { open $config } else { {} }
    let mappings = ($credentials.terraform? | default {})
    let tokens = ($mappings | transpose host ref | reduce --fold {} {|entry, tokens|
        if $entry.host !~ '^[a-z0-9-]+(?:\.[a-z0-9-]+)+$' or ($entry.ref | describe) != 'string' or $entry.ref !~ '^op://.+$' {
            error make {msg: $"Expected Terraform hostnames and 1Password secret references in ($config)"}
        }
        let name = ('TF_TOKEN_' + ($entry.host | str replace --all '-' '__' | str replace --all '.' '_'))
        $tokens | insert $name $entry.ref
    })

    let github_ref = $credentials.github?
    if $github_ref != null and (($github_ref | describe) != 'string' or $github_ref !~ '^op://.+$') {
        error make {msg: $"Expected github to be a 1Password secret reference or null in ($config)"}
    }
    let github = if $github_ref != null {
        $github_ref
    } else if ($env.GH_TOKEN? | default '') != '' {
        $env.GH_TOKEN
    } else if ($env.GITHUB_TOKEN? | default '') != '' {
        $env.GITHUB_TOKEN
    } else {
        try { ^gh auth token --hostname github.com | str trim } catch { '' }
    }
    let credentials = if $github == '' { $tokens } else { $tokens | insert GH_TOKEN $github }

    with-env $credentials {
        if ($tokens | is-empty) and not ($github | str starts-with 'op://') {
            ^omp ...$args
        } else {
            ^op run --no-masking -- omp ...$args
        }
    }
}
