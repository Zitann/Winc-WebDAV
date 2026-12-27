use strict;
use warnings;
use JSON::PP;
use Digest::SHA qw(sha256_hex);
use IO::Compress::Zip qw($ZipError);
use IO::Uncompress::Unzip qw($UnzipError);
use File::Temp qw(tempdir tempfile);
use File::Path qw(make_path);
use File::Basename qw(dirname);
use File::Copy qw(copy);
use Fcntl qw(:flock);
use MIME::Base64 qw(encode_base64);
use Encode qw(decode encode FB_CROAK);

my $json = JSON::PP->new->utf8->canonical;
my $home = $ENV{HOME} or die "HOME is not set\n";
my $xdg = $ENV{XDG_CONFIG_HOME} // '';
my $root = $ENV{DAV_SYNC_TEST_ROOT} //
 ($^O eq 'darwin' ? "$home/Library/Application Support/winc" : ($xdg =~ m!^/! ? $xdg : "$home/.config").'/winc');
my $state = $ENV{DAV_SYNC_TEST_STATE} //
 ($^O eq 'darwin' ? "$home/Library/Application Support/zitann.webdav" : "$home/.local/state/zitann.webdav");
my $max_zip = 100 * 1024 * 1024;
my $max_data = 300 * 1024 * 1024;
my $max_files = 20000;
my %portable = (
 editor => [qw(font size fontLigatures tabWidth autoSave restoreFolder defaultLanguage dropFolder wordWrap wholeLines minimap markUnsavedChanges inlineDiagnostics bracketPairGuides smoothCaretMovement closeTabOnDoubleClick renameOnTabClick)],
 ui => [qw(size fontWeight titleBarStyle)], tree => ['previewOnClick'], markdown => [qw(strictLineBreaks textWidth fitTablesToTextWidth)],
 terminal => [qw(enabled size cursorStyle startFolder)], git => [qw(enabled confirmPush)], remote => ['enabled'],
 keyboard => ['keymap'], format => [qw(onSave fixOnSave)], files => ['trimTrailingWhitespace'], lsp => [qw(enabled autoStart)]
);
sub label { $_[0] eq 'settings' ? '设置' : '插件' }
sub read_bytes { open my $f, '<:raw', $_[0] or die "Cannot read file: $!\n"; local $/; return <$f> // '' }
sub write_bytes { open my $f, '>:raw', $_[0] or die "Cannot write file: $!\n"; print {$f} $_[1] or die "Write failed: $!\n"; close $f or die "Write failed: $!\n" }
sub read_json { my $v = $json->decode(read_bytes($_[0])); die "Expected JSON object\n" unless ref($v) eq 'HASH'; $v }
sub write_json { write_bytes($_[1], $json->encode($_[0])) }
sub safe_settings {
 my ($data) = @_; my %safe;
 for my $section (keys %portable) {
  next unless ref($data->{$section}) eq 'HASH';
  for my $key (@{$portable{$section}}) {
   my $v = $data->{$section}{$key};
   next unless defined $v && (!ref($v) || JSON::PP::is_bool($v));
   $safe{$section}{$key} = $v;
  }
 }
 for my $key (qw(theme darkTheme)) { $safe{$key} = $data->{$key} if defined $data->{$key} && !ref($data->{$key}); }
 return \%safe;
}
sub plugin_id { $_[0] ne 'zitann.webdav' && $_[0] =~ /\A[a-z0-9_-]+(?:\.[a-z0-9_-]+)+\z/; }
sub safe_path {
 my ($name) = @_; my @parts = split '/', $name, -1;
 return 0 unless @parts >= 3 && $parts[0] eq 'plugins' && plugin_id($parts[1]);
 for (@parts) { return 0 if !length || /[<>:"\\|?*\x00-\x1f]|[. ]\z/ || /\A(?:CON|PRN|AUX|NUL|COM[1-9\x{b9}\x{b2}\x{b3}]|LPT[1-9\x{b9}\x{b2}\x{b3}])(?:\.|\z)/i; }
 return 1;
}
sub children { opendir my $d, $_[0] or die "Cannot read directory: $!\n"; return sort grep { $_ ne '.' && $_ ne '..' } readdir $d; }
sub collect {
 my ($path, $name, $out) = @_;
 die "Plugin contains a symlink or a special file\n" if -l $path || !(-d _ || -f _);
 if (-d _) { collect("$path/$_", "$name/$_", $out) for children($path); return; }
 die "Invalid plugin path\n" unless safe_path($name);
 push @$out, [$path, $name];
 die "Too many plugin files\n" if @$out >= $max_files;
}
sub make_snapshot {
 my ($zip, $scope) = @_;
 die "Winc config is missing or is a symlink: $root/config.json\n" unless -f "$root/config.json" && !-l "$root/config.json" && !-l $root;
 my $config = read_json("$root/config.json");
 my $meta = { format => 1, settings => {}, active => {} };
 my @files;
 if ($scope eq 'settings') { $meta->{settings} = safe_settings($config); }
 elsif (-d "$root/plugins") {
  die "Plugin directory is a symlink\n" if -l "$root/plugins";
  for my $id (children("$root/plugins")) {
   my $dir = "$root/plugins/$id";
   next unless plugin_id($id) && -d $dir;
   die "Invalid installed plugin: $id\n" if -l $dir || -l "$dir/plugin.json" || (read_json("$dir/plugin.json")->{id} // '') ne $id;
   my $active = $config->{plugins}{active}{$id};
   $meta->{active}{$id} = JSON::PP::is_bool($active) && $active ? JSON::PP::true : JSON::PP::false;
   collect($dir, "plugins/$id", \@files);
  }
 }
 my $metadata = $json->encode($meta); my $total = length $metadata;
 die "Settings exceed limits\n" if $total > 1024 * 1024;
 my $z = IO::Compress::Zip->new($zip, Name => 'snapshot.json') or die "$ZipError\n";
 $z->print($metadata) or die "$ZipError\n";
 for my $file (@files) {
  my ($path,$name) = @$file;
  $z->newStream(Name => $name, Efs => 1) or die "$ZipError\n";
  open my $f, '<:raw', $path or die "Cannot read plugin file\n";
  my ($buf,$n);
  while ($n = read($f,$buf,65536)) { $total += $n; die "Snapshot exceeds size limits\n" if $total > $max_data; $z->print($buf) or die "$ZipError\n"; }
  die "Cannot read plugin file\n" unless defined $n;
 }
 $z->close or die "$ZipError\n";
 die "Compressed snapshot exceeds 100 MiB\n" if -s $zip > $max_zip;
}
sub inspect_snapshot {
 my ($zip,$scope,$stage) = @_;
 make_path($stage);
 die "Invalid snapshot file\n" if !-f $zip || -l $zip || -s $zip > $max_zip;
 my $z = IO::Uncompress::Unzip->new($zip, Strict => 1, Transparent => 0) or die "Invalid ZIP: $UnzipError\n";
 my (%seen,%ids,@records,$meta);
 my ($count,$total,$next) = (0,0,0);
 do {
  my $name = $z->getHeaderInfo->{Name};
  $name = decode('UTF-8', $name, FB_CROAK) unless utf8::is_utf8($name);
  die "Unexpected snapshot path\n" unless $name eq 'snapshot.json' || ($scope eq 'plugins' && safe_path($name));
  die "Duplicate path or too many files\n" if $seen{lc $name}++ || ++$count > $max_files;
  my ($buf,$n); my $digest = Digest::SHA->new(256);
  if ($name eq 'snapshot.json') {
   my $bytes = '';
   while (($n = $z->read($buf,65536)) > 0) { $bytes .= $buf; die "Snapshot metadata too large\n" if length($bytes) > 1024 * 1024; }
   $total += length($bytes); $meta = $json->decode($bytes);
  } else {
   my ($id) = $name =~ m!^plugins/([^/]+)/!;
   $ids{$id} = 1;
   my $dest = "$stage/".encode('UTF-8', $name);
   make_path(dirname($dest));
   open my $f, '>:raw', $dest or die "Cannot stage plugin: $!\n";
   while (($n = $z->read($buf,65536)) > 0) { $total += $n; die "Snapshot exceeds size limits\n" if $total > $max_data; print {$f} $buf or die "Cannot stage plugin\n"; $digest->add($buf); }
   close $f or die "Cannot stage plugin\n";
   push @records, $json->encode([$name, $digest->hexdigest]);
  }
  die "Invalid ZIP data: $UnzipError\n" if $n < 0 || $total > $max_data;
 } while (($next = $z->nextStream()) > 0);
 die "Invalid ZIP data: $UnzipError\n" if $next < 0;
 die "Invalid snapshot metadata\n" unless ref($meta) eq 'HASH' && ($meta->{format} // 0) == 1 && ref($meta->{settings}) eq 'HASH' && ref($meta->{active}) eq 'HASH';
 if ($scope eq 'settings') { push @records, $json->encode(safe_settings($meta->{settings})); }
 else {
  for my $id (sort keys %ids) {
   die "Invalid plugin in snapshot\n" unless (read_json("$stage/plugins/$id/plugin.json")->{id} // '') eq $id && JSON::PP::is_bool($meta->{active}{$id});
   push @records, $json->encode([$id,$meta->{active}{$id}]);
  }
 }
 return (sha256_hex(join "\n", sort @records),$meta,[sort keys %ids]);
}
sub require_tool {
 my ($name) = @_;
 for my $dir (split /:/, ($ENV{PATH} // '')) { return if -f "$dir/$name" && -x _; }
 die "$name is not available on PATH\n";
}
# 统一 curl 网络层；返回 (状态码, 强 ETag)
sub http {
 my ($method,$scope,$path,$tag,$work) = @_;
 my $url = $ENV{DAV_SYNC_URL} // '';
 die "Use an HTTPS WebDAV parent URL without credentials, query or fragment\n" unless $url =~ m!\Ahttps://[^/?\#\s@]+(?:/[^?\#\s]*)?\z!;
 $url =~ s!/+$!!;
 $url .= '/Winc/'; $url .= "winc-$scope-v1.zip" unless $method eq 'MKCOL';
 my ($user,$password) = map { $ENV{$_} // '' } qw(DAV_SYNC_USER DAV_SYNC_PASSWORD);
 die "Provide both WebDAV username and password, or neither\n" if (!!length($user) != !!length($password)) || $user =~ /:/;
 my ($cf,$config) = tempfile(DIR => $work); close $cf;
 if (length $user) { write_bytes($config,'header = "Authorization: Basic '.encode_base64("$user:$password",'')."\"\n"); }
 else { write_bytes($config,''); }
 my $headers = "$work/headers";
 my @args = ('curl','-q','--config',$config,'--silent','--globoff','--proto','=https','--max-time','120','--max-filesize',$max_zip,'--request',$method,'--dump-header',$headers,'--output',($method eq 'GET' ? $path : '/dev/null'),'--write-out','%{http_code}');
 push @args, '--upload-file',$path,'--header',($tag eq '*' ? 'If-None-Match: *' : "If-Match: $tag") if $method eq 'PUT' && length $tag;
 push @args, '--url',$url;
 open my $f, '-|', @args or die "Cannot start curl\n";
 my $status = do { local $/; <$f> }; my $ok = close $f; unlink $config;
 die "WebDAV transport failed\n" unless $ok && defined $status && $status =~ /\A\d{3}\z/;
 die "Remote changed during sync; sync again\n" if $method eq 'PUT' && $status eq '412';
 die "WebDAV $method failed (HTTP $status)\n" unless ($method eq 'GET' && $status eq '200') || ($method eq 'MKCOL' && ($status eq '201' || $status eq '405')) || ($method eq 'PUT' && ($status eq '200' || $status eq '201' || $status eq '204'));
 my $etag = '';
 if ($method eq 'GET') {
  my ($strong) = read_bytes($headers) =~ /^ETag:[ \t]*("[\x21\x23-\x7e]*")[ \t]*\r?$/mi;
  $etag = $strong // '';
 }
 return ($status, $etag);
}
sub save_base { write_bytes("$_[0].new",$json->encode({local=>$_[1],remote=>$_[2]})); rename "$_[0].new",$_[0] or die "Cannot update sync baseline\n"; }
sub pending_path { "$state/pending-$_[0].json" }
sub save_pending {
 my ($scope,$expected,$remote,$base,$rzip,$lzip,$conflict) = @_;
 write_json({ scope=>$scope, expected=>$expected, remote=>$remote, baseline=>$base, remoteZip=>$rzip, localZip=>$lzip, conflict=>($conflict ? JSON::PP::true : JSON::PP::false), at=>time() }, pending_path($scope));
}
sub clear_pending {
 my ($scope,$pending) = @_;
 for my $key (qw(remoteZip localZip)) { unlink $pending->{$key} if $pending->{$key} && -f $pending->{$key}; }
 unlink pending_path($scope);
}
sub restore {
 my ($scope,$meta,$ids,$stage) = @_;
 my $cfg = read_json("$root/config.json");
 if ($scope eq 'settings') {
  my $new = safe_settings($meta->{settings});
  for my $k (keys %$new) { if (ref($new->{$k}) eq 'HASH') { $cfg->{$k} = { %{$cfg->{$k} // {}}, %{$new->{$k}} }; } else { $cfg->{$k}=$new->{$k}; } }
 } else { $cfg->{plugins}{active}{$_}=$meta->{active}{$_} for @$ids; }
 my $backup = tempdir('webdav-backup-XXXXXXXX', DIR => $root);
 make_path("$backup/plugins");
 copy("$root/config.json","$backup/config.json") or die "Cannot back up settings\n";
 write_bytes("$stage/config.next",$json->encode($cfg));
 my (@moved,@added);
 eval {
  if (@$ids) { die "Plugin directory is a symlink\n" if -l "$root/plugins"; make_path("$root/plugins"); }
  for my $id (@$ids) {
   my $to="$root/plugins/$id";
   die "Unsafe plugin destination\n" if -l $to || (-e $to && !-d $to);
   if (-d $to) { rename $to,"$backup/plugins/$id" or die "Plugin backup failed\n"; push @moved,$id; }
   rename "$stage/plugins/$id",$to or die "Cannot restore plugin\n";
   push @added,$id;
  }
  rename "$stage/config.next","$root/config.json" or die "Cannot replace local config\n";
 };
 if ($@) { my $error=$@; my $ok=1; for my $id (reverse @added) { $ok=0 unless rename "$root/plugins/$id","$stage/plugins/$id"; } for my $id (reverse @moved) { $ok=0 unless rename "$backup/plugins/$id","$root/plugins/$id"; } die "$error Backup: $backup".($ok ? "\n" : " (rollback incomplete)\n"); }
 return $backup;
}
umask 0077;
make_path($state);
open my $lock,'>>',"$state/sync.lock" or die "Cannot open sync lock\n";
flock($lock,LOCK_EX|LOCK_NB) or die "Sync is already running\n";
my $action = shift(@ARGV) // 'sync';
my $scope = shift(@ARGV) // 'settings';
die "Invalid scope\n" unless $scope eq 'settings' || $scope eq 'plugins';

if ($action eq 'restore' || $action eq 'keep') {
 my $pp = pending_path($scope);
 if (!-f $pp) { print label($scope)."：当前没有待处理的冲突，可直接点击「立即同步」。\n"; exit 0; }
 my $pending = read_json($pp);
 my $work = tempdir(DIR=>$root,CLEANUP=>1);
 make_snapshot("$work/local.zip",$scope);
 my ($local) = inspect_snapshot("$work/local.zip",$scope,"$work/local");
 if ($local ne $pending->{expected}) { print label($scope)."：本地数据已再次变化，请重新点击「立即同步」后再处理冲突。\n"; exit 0; }
 my $remote = $pending->{remote};
 if ($action eq 'restore') {
  my ($meta,$ids);
  (undef,$meta,$ids) = inspect_snapshot($pending->{remoteZip},$scope,"$work/incoming");
  my $backup = restore($scope,$meta,$ids,"$work/incoming");
  make_snapshot("$work/applied.zip",$scope);
  ($local) = inspect_snapshot("$work/applied.zip",$scope,"$work/applied");
  save_base($pending->{baseline},$local,$remote);
  clear_pending($scope,$pending);
  print label($scope)."：已采用远端版本，请重启 Winc 生效。备份：$backup\n";
 } else {
  # 让下次同步识别为「本地已改、远端未变」，从而上传本地版本
  save_base($pending->{baseline},$remote,$remote);
  clear_pending($scope,$pending);
  print label($scope)."：已保留本地版本，请点击「立即同步」上传。\n";
 }
 exit 0;
}

die "Invalid action\n" unless $action eq 'sync';
require_tool('curl');
my @scopes=grep { lc($ENV{'DAV_SYNC_'.uc($_)} // '') eq 'true' } qw(settings plugins);
die "请先在插件设置中开启「同步设置」或「同步插件」。\n" unless @scopes;
my $target="$state/".sha256_hex(join "\n",map {$ENV{$_} // ''} qw(DAV_SYNC_URL DAV_SYNC_USER));
make_path($target);
my @lines;
my $needs_resolve = 0;
for my $scope (@scopes) {
 my $l = label($scope);
 eval {
  my $work=tempdir(DIR=>$target,CLEANUP=>1);
  my ($lzip,$rzip,$base)=("$work/local.zip","$work/remote.zip","$target/$scope.json");
  make_snapshot($lzip,$scope);
  my ($local)=inspect_snapshot($lzip,$scope,"$work/local");
  my ($status,$etag)=http('GET',$scope,$rzip,undef,$work);
  my $old=-f $base ? read_json($base) : undef;
  if ($status eq '404') {
   http('MKCOL',$scope,undef,undef,$work);
   http('PUT',$scope,$lzip,'*',$work);
   save_base($base,$local,$local);
   push @lines, "$l：已创建远端快照。";
  } else {
   my ($remote)=inspect_snapshot($rzip,$scope,"$work/remote");
   if ($local eq $remote || ($old && $local eq $old->{local} && $remote eq $old->{remote})) {
    save_base($base,$local,$remote);
    push @lines, "$l：已同步。";
   } elsif ($old && $local ne $old->{local} && $remote eq $old->{remote}) {
    if (!length $etag) {
     # 服务器未提供强 ETag：PUT 前重新读取远端并比对内容哈希
     my $vzip="$work/verify.zip";
     my ($vstatus)=http('GET',$scope,$vzip,undef,"$work/verify");
     die "远端快照已消失，请重试同步。\n" unless $vstatus eq '200';
     my ($verify)=inspect_snapshot($vzip,$scope,"$work/verify-stage");
     die "远端在同步期间已变化，请重试同步。\n" unless $verify eq $remote;
    }
    http('PUT',$scope,$lzip,$etag,$work);
    save_base($base,$local,$local);
    push @lines, "$l：已上传本地更改。";
   } else {
    my $conflict=!$old || $local ne $old->{local};
    my $rcopy="$target/$scope-conflict-remote.zip";
    my $lcopy=$conflict ? "$target/$scope-conflict-local.zip" : '';
    rename $rzip,$rcopy or die "Cannot save remote snapshot\n";
    rename $lzip,$lcopy or die "Cannot save local snapshot\n" if $conflict;
    save_pending($scope,$local,$remote,$base,$rcopy,$lcopy,$conflict);
    $needs_resolve = 1;
    push @lines, $conflict ? "$l：冲突（本地与远端均有修改），未覆盖。" : "$l：远端有更新，未覆盖本地。";
   }
  }
 };
 push @lines, "$l：同步失败——$@" if $@;
}
push @lines, '请运行「处理同步冲突」选择保留本地或采用远端。' if $needs_resolve;
print join("\n",@lines)."\n";
