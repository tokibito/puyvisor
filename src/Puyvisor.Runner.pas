// The GitHub Actions runner in a guest
unit Puyvisor.Runner;

interface

type
  TRunnerArchive = record
    Version: string;
    FileName: string;
    Url: string;
    Sha256: string;
  end;

  TRegistration = record
    Url: string;
    // Empty for the host name of the guest
    RunnerName: string;
    // Separated by commas; empty for only those of the runner itself
    Labels: string;
    // Whether to take the place of a runner of the same name
    Replace: Boolean;
  end;

// Reads the answer of the GitHub API about a release. Arch is `amd64` or `arm64`
function ParseRelease(const Json, Arch: string): TRunnerArchive;

// Version is such as `2.330.0`, or empty for the latest. Force replaces a registered runner
procedure InstallRunner(const VmName, Version: string; AllowSudo, Force: Boolean);

// Whether the guest has a registered runner. It may be stopped, or gone from GitHub
function IsRegistered(const VmName: string): Boolean;
procedure StartRunner(const VmName: string);

// Raises unless the values are safe to hand to the runner
procedure CheckRegistration(const Registration: TRegistration);
procedure CheckToken(const Token: string);

// The arguments of the script in the guest. The token is not among them
function RegistrationArguments(const Registration: TRegistration): string;

// Token goes to the guest over the standard input of ssh, and nowhere else
procedure RegisterRunner(
  const VmName: string;
  const Registration: TRegistration;
  const Token: string
);

implementation

uses
  Puy.Paths,
  Puy.Process,
  Puyvisor.Common,
  Puyvisor.Download,
  Puyvisor.Guest,
  Puyvisor.Vms,
  System.Hash,
  System.IOUtils,
  System.JSON,
  System.RegularExpressions,
  System.SysUtils;

const
  ReleasesUrl = 'https://api.github.com/repos/actions/runner/releases/';
  RegisterScript = '/usr/local/lib/puyvisor/register-runner';

  // Runs as root in the guest, after the archive. $1 is `sudo` or `no-sudo`, $2 is
  // `force` or `keep`. What root runs or reads later is outside of the directory of the runner,
  // which a job can change. It is a function, as the shell reads the script from the standard
  // input: it has to have read all of it before a command inside can take the rest
  InstallScript = '''
    set -eu
    main() {
    dir=/opt/actions-runner
    archive=/usr/local/lib/puyvisor/runner.tar.gz
    trap 'rm -f "$archive"' EXIT
    if [ -e "$dir/.runner" ] && [ "$2" != force ]; then
      echo "a runner is registered in this guest already, and updates itself; --force replaces it" >&2
      exit 1
    fi
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -q
    apt-get install -y -q --no-install-recommends ca-certificates curl git nftables
    id runner >/dev/null 2>&1 || useradd --create-home --shell /bin/bash runner

    systemctl stop actions-runner.service 2>/dev/null || true
    rm -rf "$dir"
    mkdir -p "$dir"
    tar -xzf "$archive" -C "$dir" --no-same-owner
    "$dir/bin/installdependencies.sh"
    cp "$dir/bin/runsvc.sh" "$dir/runsvc.sh"
    chown -R runner:runner "$dir"

    if [ "$1" = sudo ]; then
      echo 'runner ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-puyvisor-runner
      chmod 440 /etc/sudoers.d/90-puyvisor-runner
    else
      rm -f /etc/sudoers.d/90-puyvisor-runner
    fi

    cat > /usr/local/lib/puyvisor/firewall.nft <<'EOF'
    # QEMU takes these to 127.0.0.1 of the host. Jobs have no business there
    table inet puyvisor
    delete table inet puyvisor
    table inet puyvisor {
      chain output {
        type filter hook output priority 0; policy accept;
        meta skuid runner ip daddr { 10.0.2.2, 255.255.255.255 } reject
      }
    }
    EOF
    cat > /usr/local/lib/puyvisor/register-runner <<'EOF'
    #!/bin/bash
    # Runs as the user runner. The token comes on the standard input
    set -eu
    IFS= read -r ACTIONS_RUNNER_INPUT_TOKEN
    export ACTIONS_RUNNER_INPUT_TOKEN
    cd /opt/actions-runner
    exec ./config.sh --unattended "$@" </dev/null
    EOF
    chmod 755 /usr/local/lib/puyvisor/register-runner

    cat > /etc/systemd/system/puyvisor-firewall.service <<'EOF'
    [Unit]
    Description=Keep the jobs of the runner away from the host

    [Service]
    Type=oneshot
    RemainAfterExit=yes
    ExecStart=/usr/sbin/nft -f /usr/local/lib/puyvisor/firewall.nft

    [Install]
    WantedBy=multi-user.target
    EOF
    cat > /etc/systemd/system/actions-runner.service <<'EOF'
    [Unit]
    Description=GitHub Actions runner
    Wants=network-online.target
    After=network-online.target puyvisor-firewall.service
    Requires=puyvisor-firewall.service
    ConditionPathExists=/opt/actions-runner/.runner

    [Service]
    User=runner
    WorkingDirectory=/opt/actions-runner
    ExecStart=/opt/actions-runner/runsvc.sh
    KillMode=mixed
    KillSignal=SIGTERM
    TimeoutStopSec=60

    [Install]
    WantedBy=multi-user.target
    EOF
    systemctl daemon-reload
    systemctl enable -q puyvisor-firewall.service actions-runner.service
    systemctl restart puyvisor-firewall.service
    }
    main "$@" </dev/null
    ''';

function ParseRelease(const Json, Arch: string): TRunnerArchive;
begin
  Result := Default(TRunnerArchive);
  var Root := TJSONValue.Parse(Json);
  var Tag := Root.GetValue<string>('tag_name');
  if not TRegEx.IsMatch(Tag, '^v[0-9]+(\.[0-9]+)+$') then
    raise EPuyvisor.Create('not a version of the runner: ' + Tag);
  Result.Version := Tag.Substring(1);
  Result.FileName := Format(
    'actions-runner-linux-%s-%s.tar.gz',
    [IfThen(Arch = 'arm64', 'arm64', 'x64'), Result.Version]
  );
  for var Asset in Root.GetValue<TJSONArray>('assets') do
  begin
    if Asset.GetValue<string>('name') <> Result.FileName then
      Continue;
    var Digest: string;
    if not Asset.TryGetValue<string>('digest', Digest) or
        not TRegEx.IsMatch(Digest, '^sha256:[0-9a-f]{64}$') then
      raise EPuyvisor.Create('GitHub does not tell the SHA-256 of ' + Result.FileName);
    Result.Sha256 := Digest.Substring('sha256:'.Length);
    Result.Url := 'https://github.com/actions/runner/releases/download/' + Tag + '/' +
        Result.FileName;
    Exit;
  end;
  raise EPuyvisor.Create('the release has no ' + Result.FileName);
end;

function FindRelease(const Version, Arch: string): TRunnerArchive;
begin
  var Url := ReleasesUrl + 'latest';
  if Version <> '' then
  begin
    if not TRegEx.IsMatch(Version, '^[0-9]+(\.[0-9]+)+$') then
      raise EPuyvisor.Create('not a version: ' + Version);
    Url := ReleasesUrl + 'tags/v' + Version;
  end;
  Result := ParseRelease(FetchText(Url), Arch);
end;

// Returns the path. Only the last archive is kept
function FetchArchive(const Archive: TRunnerArchive): string;
begin
  EnsurePrivateDirectory(LocksDirectory);
  EnsurePrivateDirectory(RunnerDirectory);
  Result := TPath.Combine(RunnerDirectory, Archive.FileName);
  var Lock := TFileLock.Acquire(TPath.Combine(LocksDirectory, 'runner.lock'));
  try
    if TFile.Exists(Result) and
        SameText(THashSHA2.GetHashStringFromFile(Result), Archive.Sha256) then
      Exit;
    Note('Downloading ' + Archive.Url);
    DownloadVerified(Archive.Url, Result, Archive.Sha256, TSHA2Version.SHA256);
    Note('SHA-256 verified: ' + Archive.Sha256);
    for var Old in TDirectory.GetFiles(RunnerDirectory, 'actions-runner-*') do
      if Old <> Result then
        TFile.Delete(Old);
  finally
    Lock.Release;
  end;
end;

procedure RequireSuccess(const Status: TExitStatus; const What: string);
begin
  if not Status.Success then
    raise EPuyvisor.Create(Format('%s failed (%s)', [What, Status.ToString]));
end;

function IsRegistered(const VmName: string): Boolean;
begin
  var Status := GuestCommand(VmName, 'if [ -e /opt/actions-runner/.runner ]; then exit 10; fi')
      .Stdin(TStdio.Null)
      .Status;
  Result := Status.Code = 10;
  if not Result then
    RequireSuccess(Status, 'looking into the guest');
end;

procedure InstallRunner(const VmName, Version: string; AllowSudo, Force: Boolean);
begin
  // Before the download, to learn early whether it is any use
  if not Force and IsRegistered(VmName) then
    raise EPuyvisor.Create(
      'a runner is registered in the guest already, and updates itself; ' +
          '`--force` replaces it'
    );
  if Force then
    GuestCommand(VmName, 'true');
  var Archive := FindRelease(Version, LoadVm(VmName).Arch);
  var Path := FetchArchive(Archive);
  Note('Installing the runner ' + Archive.Version + ' in ' + VmName);
  RequireSuccess(
    GuestCommand(
      VmName,
      'sudo sh -c ''mkdir -p /usr/local/lib/puyvisor && cat > ' +
          '/usr/local/lib/puyvisor/runner.tar.gz'''
    )
        .Stdin(TStdio.FromFile(Path))
        .Status,
    'copying the runner'
  );
  RequireSuccess(
    GuestCommand(
      VmName,
      'sudo bash -s ' + IfThen(AllowSudo, 'sudo', 'no-sudo') + IfThen(Force, ' force', ' keep')
    )
        .Input(InstallScript + #10)
        .Status,
    'installing the runner'
  );
end;

procedure CheckRegistration(const Registration: TRegistration);
begin
  // https://HOST/OWNER/REPOSITORY, https://HOST/ORGANIZATION or https://HOST/enterprises/NAME
  if not TRegEx.IsMatch(
    Registration.Url,
    '^https://[A-Za-z0-9.-]+(:[0-9]+)?/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)?/?$'
  ) then
    raise EPuyvisor.Create('not the URL of a repository or an organization: ' + Registration.Url);
  if (Registration.RunnerName <> '') and
      not TRegEx.IsMatch(Registration.RunnerName, '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$') then
    raise EPuyvisor.Create('not a name for a runner: ' + Registration.RunnerName);
  if (Registration.Labels <> '') and
      not TRegEx.IsMatch(Registration.Labels, '^[A-Za-z0-9][A-Za-z0-9_.,-]*$') then
    raise EPuyvisor.Create('not a list of labels: ' + Registration.Labels);
end;

procedure CheckToken(const Token: string);
begin
  // The message must not have the token in it
  if not TRegEx.IsMatch(Token, '^[A-Za-z0-9_-]{8,255}$') then
    raise EPuyvisor.Create('this is not a registration token');
end;

function RegistrationArguments(const Registration: TRegistration): string;
begin
  Result := '--url ' + ShellQuote(Registration.Url);
  if Registration.RunnerName <> '' then
    Result := Result + ' --name ' + ShellQuote(Registration.RunnerName);
  if Registration.Labels <> '' then
    Result := Result + ' --labels ' + ShellQuote(Registration.Labels);
  if Registration.Replace then
    Result := Result + ' --replace';
end;

procedure RegisterRunner(
  const VmName: string;
  const Registration: TRegistration;
  const Token: string
);
begin
  CheckRegistration(Registration);
  CheckToken(Token);
  // In one go, so that a lost connection does not leave a registered runner that does not run
  var Script := 'test -x %0:s || { echo "run \`puyvisor runner install\` first" >&2; exit 1; }; ' +
      'sudo -H -u runner %0:s %1:s && sudo systemctl start actions-runner.service';
  RequireSuccess(
    GuestCommand(VmName, Format(Script, [RegisterScript, RegistrationArguments(Registration)]))
        .Input(Token + #10)
        .Status,
    'registering the runner'
  );
end;

procedure StartRunner(const VmName: string);
begin
  RequireSuccess(
    GuestCommand(VmName, 'sudo systemctl start actions-runner.service')
        .Stdin(TStdio.Null)
        .Status,
    'starting the runner'
  );
end;

end.
