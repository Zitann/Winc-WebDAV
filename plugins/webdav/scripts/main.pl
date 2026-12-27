use strict;
use warnings;
use JSON::PP;
use File::Find;
use File::Basename qw(dirname);
use File::Spec;

binmode(STDIN, ':raw');
binmode(STDOUT, ':raw');
$| = 1;

my $json = JSON::PP->new->utf8;
my %settings;
my $secret = '';
my $secret_id;
my $pick_id;
my @pick_items;
my @pick_actions;
my @pick_actions;
my $next_id = 1;
my $dir = File::Spec->rel2abs(dirname(__FILE__));

sub send_frame {
    my ($obj) = @_;
    my $bytes = $json->encode($obj);
    print STDOUT "Content-Length: " . length($bytes) . "\r\n\r\n" . $bytes;
}
sub send_notify {
    my ($message, $level) = @_;
    my $p = { message => $message };
    $p->{level} = $level if defined $level && length $level;
    send_frame({ jsonrpc => '2.0', method => 'winc/notify', params => $p });
}
sub read_exact {
    my ($n) = @_;
    my $out = '';
    while (length($out) < $n) {
        my $buf;
        my $got = read(STDIN, $buf, $n - length($out));
        return undef unless defined $got && $got > 0;
        $out .= $buf;
    }
    return $out;
}
sub read_header_line {
    my $out = '';
    while (1) {
        my $ch = read_exact(1);
        return undef unless defined $ch;
        last if $ch eq "\n";
        $out .= $ch;
    }
    $out =~ s/\r\z//;
    return $out;
}
sub read_frame {
    my $len;
    while (1) {
        my $line = read_header_line();
        return undef unless defined $line;
        if ($line eq '') { last if defined $len; next; }
        $len = $1 if $line =~ /\AContent-Length:\s*(\d+)\s*\z/i;
    }
    return undef unless defined $len && $len > 0 && $len <= 4194304;
    my $body = read_exact($len);
    return undef unless defined $body;
    return eval { $json->decode($body) };
}
sub state_dir {
    return $ENV{DAV_SYNC_TEST_STATE} if $ENV{DAV_SYNC_TEST_STATE};
    my $home = $ENV{HOME} // '';
    my $xdg = $ENV{XDG_CONFIG_HOME} // '';
    return $^O eq 'darwin' ? "$home/Library/Application Support/zitann.webdav"
        : ($xdg =~ m!^/! ? $xdg : "$home/.local/state") . '/zitann.webdav';
}
sub pending_scopes {
    my $state = state_dir();
    my @scopes;
    return () unless -d $state;
    find({ wanted => sub {
        return unless -f $_ && /\Apending-(settings|plugins)\.json\z/;
        push @scopes, $1 unless grep { $_ eq $1 } @scopes;
    }, no_chdir => 1 }, $state);
    return grep { my $s = $_; grep { $_ eq $s } @scopes } ('settings', 'plugins');
}
sub label { $_[0] eq 'settings' ? '设置' : '插件' }
sub invoke_sync {
    my ($action, $scope) = @_;
    my @args = ($^X, "$dir/sync.pl", $action);
    push @args, $scope if defined $scope;
    open my $fh, '-|', @args or return '无法启动同步脚本。';
    my $out = do { local $/; <$fh> } // '';
    close $fh;
    $out =~ s/^\s+|\s+\z//g;
    $out =~ s/\r?\n/ /g;
    return length($out) ? $out : '同步未产生输出。';
}
my $pending_sync = 0;
sub request_sync {
    $pending_sync = 1;
    $secret_id = $next_id++;
    send_frame({ jsonrpc => '2.0', id => $secret_id, method => 'winc/getSecret', params => { key => 'password' } });
}
sub run_sync {
    $pending_sync = 0;
    $ENV{DAV_SYNC_URL} = $settings{url} // '';
    $ENV{DAV_SYNC_USER} = $settings{username} // '';
    $ENV{DAV_SYNC_PASSWORD} = $secret;
    $ENV{DAV_SYNC_SETTINGS} = $settings{syncSettings} ? 'true' : 'false';
    $ENV{DAV_SYNC_PLUGINS} = $settings{syncPlugins} ? 'true' : 'false';
    my $message = invoke_sync('sync');
    my @scopes = pending_scopes();
    if (!@scopes) { send_notify($message); return; }
    @pick_items = ();
    @pick_actions = ();
    for my $scope (@scopes) {
        my $l = label($scope);
        push @pick_items, { label => "$l：保留本地（下次同步上传）" };
        push @pick_actions, { action => 'keep', scope => $scope };
        push @pick_items, { label => "$l：采用远端（重启 Winc 生效）" };
        push @pick_actions, { action => 'restore', scope => $scope };
    }
    $pick_id = $next_id++;
    send_frame({ jsonrpc => '2.0', id => $pick_id, method => 'winc/showPick',
        params => { title => '处理同步冲突', items => \@pick_items } });
}
sub handle_pick_response {
    my ($msg) = @_;
    $pick_id = undef;
    if (my $err = $msg->{error}) {
        my $code = $err->{code} // 0;
        if ($code == -32004) { send_notify('检测到冲突，请再次点击「立即同步」以选择处理方式。'); }
        elsif ($code != -32800) { send_notify("无法弹出选择窗口：" . ($err->{message} // ''), 'error'); }
        return;
    }
    my $idx = $msg->{result}{index};
    return unless defined $idx && $idx >= 0 && $idx < @pick_actions;
    my $chosen = $pick_actions[$idx];
    send_notify(invoke_sync($chosen->{action}, $chosen->{scope}));
}

while (defined(my $msg = read_frame())) {
    if (defined $msg->{id} && !defined $msg->{method}) {
        if (defined $secret_id && $msg->{id} == $secret_id) {
            $secret_id = undef;
            if (ref($msg->{result}) eq 'HASH') {
                $secret = $msg->{result}{value} // '';
            } elsif (defined $msg->{result} && !ref($msg->{result})) {
                $secret = $msg->{result};
            } else {
                $secret = '';
            }
            run_sync() if $pending_sync;
            next;
        }
        if (defined $pick_id && $msg->{id} == $pick_id) {
            handle_pick_response($msg);
            next;
        }
        next;
    }
    my $method = $msg->{method} // '';
    if ($method eq 'winc/initialize') {
        %settings = %{ $msg->{params}{settings} // {} } if ref($msg->{params}) eq 'HASH';
    } elsif ($method eq 'winc/settingsChanged') {
        %settings = %{ $msg->{params}{settings} // {} } if ref($msg->{params}) eq 'HASH';
    } elsif ($method eq 'winc/action') {
        request_sync() if ($msg->{params}{action} // '') eq 'sync';
    } elsif ($method eq 'winc/exit') {
        exit 0;
    } elsif (defined $msg->{id}) {
        send_frame({ jsonrpc => '2.0', id => $msg->{id}, result => undef });
    }
}
