def --wrapped omp [...args: string] {
    let config = ($env.TF_CLI_CONFIG_FILE? | default '~/.terraformrc' | path expand)
    let helper = (open --raw $config | parse --regex '(?ms)^[ \t]*credentials_helper\s+"1password"\s*\{\s*args\s*=\s*(?<mappings>\[.*?\])\s*\}' | first)
    let mappings = ($helper.mappings | str replace --regex ',\s*\]$' ']' | from json --strict)
    if ($mappings | is-empty) {
        error make {msg: 'No Terraform token mappings in the 1Password helper'}
    }

    let tokens = ($mappings | reduce --fold {} {|mapping, tokens|
        let entry = ($mapping | parse --regex '^(?<host>[a-z0-9-]+(?:\.[a-z0-9-]+)+)=(?<ref>op://.+)$' | get 0?)
        if $entry == null {
            error make {msg: 'Expected HOST=op://... mappings in the Terraform 1Password helper'}
        }
        let name = ('TF_TOKEN_' + ($entry.host | str replace --all '-' '__' | str replace --all '.' '_'))
        $tokens | upsert $name $entry.ref
    })

    let github = ($env.OMP_GH_TOKEN_REF? | default '')
    if $github != '' and not ($github | str starts-with 'op://') {
        error make {msg: 'OMP_GH_TOKEN_REF must be a 1Password secret reference'}
    }
    let github = if $github != '' {
        $github
    } else if ($env.GH_TOKEN? | default '') != '' {
        $env.GH_TOKEN
    } else if ($env.GITHUB_TOKEN? | default '') != '' {
        $env.GITHUB_TOKEN
    } else {
        try { ^gh auth token --hostname github.com | str trim } catch { '' }
    }
    let credentials = if $github == '' { $tokens } else { $tokens | insert GH_TOKEN $github }

    with-env $credentials {
        ^op run --no-masking -- omp ...$args
    }
}
