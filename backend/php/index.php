<?php
declare(strict_types=1);

$privateConfig = dirname(__DIR__, 5) . '/.ren-private-config.php';
if (is_file($privateConfig)) require_once $privateConfig;

header('Content-Type: application/json; charset=utf-8');
header('X-Content-Type-Options: nosniff');
header('Cache-Control: no-store');

$method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
$path = parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) ?: '/';
$base = rtrim(getenv('REN_BASE_PATH') ?: '/api', '/');
if ($base !== '' && str_starts_with($path, $base)) $path = substr($path, strlen($base)) ?: '/';

function respond(int $status, array $body): never { http_response_code($status); echo json_encode($body, JSON_UNESCAPED_SLASHES); exit; }
function config(string $key): string { $v = getenv($key); if ($v === false || $v === '') respond(503, ['error'=>'service_not_configured']); return $v; }
function db(): PDO {
    static $pdo;
    if ($pdo instanceof PDO) return $pdo;
    $pdo = new PDO('mysql:host='.config('REN_DB_HOST').';dbname='.config('REN_DB_NAME').';charset=utf8mb4', config('REN_DB_USER'), config('REN_DB_PASSWORD'), [PDO::ATTR_ERRMODE=>PDO::ERRMODE_EXCEPTION, PDO::ATTR_DEFAULT_FETCH_MODE=>PDO::FETCH_ASSOC, PDO::ATTR_EMULATE_PREPARES=>false]);
    return $pdo;
}
function input(): array { $v = json_decode(file_get_contents('php://input') ?: '', true); if (!is_array($v)) respond(400, ['error'=>'invalid_json']); return $v; }
function bearer(): string { $h=$_SERVER['HTTP_AUTHORIZATION'] ?? ''; if (!preg_match('/^Bearer ([A-Za-z0-9._~-]{32,256})$/', $h, $m)) respond(401,['error'=>'unauthorized']); return $m[1]; }
function auth_device(): array {
    $hash = hash('sha256', bearer());
    $q = db()->prepare('SELECT d.id,d.user_id,d.name,d.role FROM devices d JOIN device_tokens t ON t.device_id=d.id WHERE t.token_hash=? AND t.revoked_at IS NULL AND d.revoked_at IS NULL LIMIT 1');
    $q->execute([$hash]); $d=$q->fetch(); if (!$d) respond(401,['error'=>'invalid_token']);
    db()->prepare('UPDATE devices SET last_seen_at=UTC_TIMESTAMP() WHERE id=?')->execute([$d['id']]); return $d;
}
function uuid(): string { return sprintf('%04x%04x-%04x-%04x-%04x-%04x%04x%04x', random_int(0,65535),random_int(0,65535),random_int(0,65535),random_int(0,4095)|0x4000,random_int(0,16383)|0x8000,random_int(0,65535),random_int(0,65535),random_int(0,65535)); }

if ($method==='GET' && $path==='/') { header('Content-Type: text/html; charset=utf-8'); echo '<!doctype html><meta name="viewport" content="width=device-width"><title>REN Remote SIM</title><style>body{font:16px system-ui;max-width:650px;margin:12vh auto;padding:24px;color:#17244d;background:#f5f6fa}main{background:white;border-radius:18px;padding:30px}</style><main><h1>REN Remote SIM</h1><p>Backend service is online. SMS gateway pairing is not enabled until an Android gateway is connected.</p><a href="health">Service health</a></main>'; exit; }
if ($method==='GET' && $path==='/health') { try { db()->query('SELECT 1'); respond(200,['ok'=>true,'service'=>'ren-php-api','apiReady'=>true]); } catch (Throwable $e) { error_log('REN health database unavailable'); respond(503,['ok'=>false,'service'=>'ren-php-api','apiReady'=>false]); } }

if ($method==='POST' && $path==='/v1/register') {
    $b=input(); $email=strtolower(trim((string)($b['email']??''))); $password=(string)($b['password']??''); $name=trim((string)($b['deviceName']??'')); $role=(string)($b['role']??'');
    if (!filter_var($email,FILTER_VALIDATE_EMAIL) || strlen($password)<12 || strlen($password)>200 || $name==='' || !in_array($role,['gateway','remote'],true)) respond(422,['error'=>'invalid_registration','message'=>'Use a valid email, password of at least 12 characters, device name and gateway/remote role.']);
    $pdo=db(); $pdo->beginTransaction();
    try { $q=$pdo->prepare('SELECT id,password_hash FROM users WHERE email=? LIMIT 1'); $q->execute([$email]); $u=$q->fetch();
        if ($u) { if (!password_verify($password,$u['password_hash'])) { $pdo->rollBack(); respond(401,['error'=>'invalid_credentials']); } $uid=$u['id']; }
        else { $uid=uuid(); $pdo->prepare('INSERT INTO users(id,email,password_hash,created_at) VALUES(?,?,?,UTC_TIMESTAMP())')->execute([$uid,$email,password_hash($password,PASSWORD_DEFAULT)]); }
        $did=uuid(); $token=rtrim(strtr(base64_encode(random_bytes(48)),'+/','-_'),'=');
        $pdo->prepare('INSERT INTO devices(id,user_id,name,role,created_at,last_seen_at) VALUES(?,?,?,?,UTC_TIMESTAMP(),UTC_TIMESTAMP())')->execute([$did,$uid,$name,$role]);
        $pdo->prepare('INSERT INTO device_tokens(device_id,token_hash,created_at) VALUES(?,?,UTC_TIMESTAMP())')->execute([$did,hash('sha256',$token)]);
        if ($role==='gateway') $pdo->prepare("INSERT INTO sim_gateways(device_id,status,updated_at) VALUES(?,'online',UTC_TIMESTAMP())")->execute([$did]);
        $pdo->commit(); respond(201,['deviceId'=>$did,'accessToken'=>$token,'tokenType'=>'Bearer']);
    } catch (PDOException $e) { if ($pdo->inTransaction()) $pdo->rollBack(); if ((string)$e->getCode()==='23000') respond(409,['error'=>'registration_conflict']); error_log('REN registration database failure'); respond(503,['error'=>'service_unavailable']); }
}

$device=auth_device();
if ($method==='POST' && $path==='/v1/pairings') {
    if ($device['role']!=='gateway') respond(403,['error'=>'gateway_required']);
    $code=strtoupper(bin2hex(random_bytes(5))); $expires=time()+300;
    db()->prepare('DELETE FROM device_pairings WHERE gateway_device_id=? AND consumed_at IS NULL')->execute([$device['id']]);
    db()->prepare('INSERT INTO device_pairings(gateway_device_id,pairing_code_hash,expires_at) VALUES(?,?,FROM_UNIXTIME(?))')->execute([$device['id'],hash('sha256',$code),$expires]);
    respond(201,['code'=>$code,'expiresInSeconds'=>300]);
}
if ($method==='POST' && $path==='/v1/pairings/claim') {
    if ($device['role']!=='remote') respond(403,['error'=>'remote_required']); $b=input(); $code=strtoupper(trim((string)($b['code']??'')));
    if (!preg_match('/^[A-F0-9]{10}$/',$code)) respond(422,['error'=>'invalid_code']);
    $pdo=db(); $pdo->beginTransaction();
    try { $q=$pdo->prepare('SELECT id,gateway_device_id FROM device_pairings WHERE pairing_code_hash=? AND expires_at>UTC_TIMESTAMP() AND consumed_at IS NULL FOR UPDATE'); $q->execute([hash('sha256',$code)]); $p=$q->fetch();
        if (!$p) { $pdo->rollBack(); respond(404,['error'=>'pairing_expired_or_invalid']); }
        $pdo->prepare('UPDATE device_pairings SET consumed_at=UTC_TIMESTAMP() WHERE id=?')->execute([$p['id']]);
        $pdo->prepare('INSERT INTO device_permissions(gateway_device_id,remote_device_id,allow_sms,allow_calls,created_at) VALUES(?,?,1,0,UTC_TIMESTAMP()) ON DUPLICATE KEY UPDATE allow_sms=1,revoked_at=NULL')->execute([$p['gateway_device_id'],$device['id']]); $pdo->commit();
        respond(201,['gatewayId'=>$p['gateway_device_id'],'smsAuthorized'=>true,'callsAuthorized'=>false]);
    } catch (PDOException $e) { if ($pdo->inTransaction()) $pdo->rollBack(); error_log('REN pairing database failure'); respond(503,['error'=>'service_unavailable']); }
}
if ($method==='GET' && $path==='/v1/devices') { $q=db()->prepare('SELECT d.id,d.name,d.role,d.last_seen_at,p.allow_sms,p.allow_calls FROM device_permissions p JOIN devices d ON d.id=p.remote_device_id WHERE p.gateway_device_id=? AND p.revoked_at IS NULL AND d.revoked_at IS NULL'); $q->execute([$device['id']]); respond(200,['devices'=>$q->fetchAll()]); }
if ($method==='DELETE' && preg_match('#^/v1/devices/([a-f0-9-]{36})$#i',$path,$m)) { $q=db()->prepare('UPDATE device_permissions SET revoked_at=UTC_TIMESTAMP() WHERE gateway_device_id=? AND remote_device_id=?'); $q->execute([$device['id'],$m[1]]); respond(200,['revoked'=>$q->rowCount()>0]); }
if ($method==='POST' && $path==='/v1/gateway/heartbeat') { if ($device['role']!=='gateway') respond(403,['error'=>'gateway_required']); db()->prepare("INSERT INTO sim_gateways(device_id,status,updated_at) VALUES(?,'online',UTC_TIMESTAMP()) ON DUPLICATE KEY UPDATE status='online',updated_at=UTC_TIMESTAMP()")->execute([$device['id']]); respond(200,['ok'=>true]); }
if ($method==='GET' && preg_match('#^/v1/gateways/([a-f0-9-]{36})/status$#i',$path,$m)) { if ($device['role']!=='remote') respond(403,['error'=>'remote_required']); $q=db()->prepare('SELECT s.status,s.updated_at,TIMESTAMPDIFF(SECOND,s.updated_at,UTC_TIMESTAMP()) AS age FROM sim_gateways s JOIN device_permissions p ON p.gateway_device_id=s.device_id WHERE s.device_id=? AND p.remote_device_id=? AND p.allow_sms=1 AND p.revoked_at IS NULL LIMIT 1'); $q->execute([$m[1],$device['id']]); $r=$q->fetch(); if (!$r) respond(403,['error'=>'gateway_not_authorized']); $online=(int)$r['age']<30; respond(200,['online'=>$online,'lastSeen'=>$r['updated_at']]); }
if ($method==='POST' && $path==='/v1/sms/incoming') { if ($device['role']!=='gateway') respond(403,['error'=>'gateway_required']); $b=input(); $external=trim((string)($b['id']??'')); $sender=trim((string)($b['from']??'')); $body=(string)($b['body']??''); if ($external===''||$sender===''||$body===''||strlen($body)>12000) respond(422,['error'=>'invalid_message']); $q=db()->prepare('INSERT IGNORE INTO sms_messages(gateway_device_id,external_id,sender,message_ciphertext,received_at) VALUES(?,?,?,?,?)'); $q->execute([$device['id'],$external,$sender,$body,$b['receivedAt']??gmdate('Y-m-d H:i:s')]); respond(202,['accepted'=>true,'duplicate'=>$q->rowCount()===0]); }
if ($method==='GET' && $path==='/v1/sms/messages') { $gateway=trim((string)($_GET['gatewayId']??'')); $q=db()->prepare('SELECT 1 FROM device_permissions WHERE gateway_device_id=? AND remote_device_id=? AND allow_sms=1 AND revoked_at IS NULL'); $q->execute([$gateway,$device['id']]); if (!$q->fetchColumn()) respond(403,['error'=>'sms_not_authorized']); $q=db()->prepare('SELECT external_id AS id,sender AS from_number,message_ciphertext AS body,received_at FROM sms_messages WHERE gateway_device_id=? ORDER BY received_at DESC LIMIT 100'); $q->execute([$gateway]); respond(200,['messages'=>$q->fetchAll()]); }
if ($method==='POST' && $path==='/v1/sms/requests') { if ($device['role']!=='remote') respond(403,['error'=>'remote_required']); $b=input(); $gateway=trim((string)($b['gatewayId']??'')); $to=trim((string)($b['to']??'')); $body=(string)($b['body']??''); if ($gateway===''||$to===''||$body===''||strlen($body)>12000) respond(422,['error'=>'invalid_message']); $q=db()->prepare('SELECT 1 FROM device_permissions WHERE gateway_device_id=? AND remote_device_id=? AND allow_sms=1 AND revoked_at IS NULL'); $q->execute([$gateway,$device['id']]); if (!$q->fetchColumn()) respond(403,['error'=>'sms_not_authorized']); $id=uuid(); db()->prepare("INSERT INTO sms_requests(id,remote_device_id,gateway_device_id,recipient,message_ciphertext,status,created_at) VALUES(?,?,?,?,?,'queued',UTC_TIMESTAMP())")->execute([$id,$device['id'],$gateway,$to,$body]); respond(202,['id'=>$id,'status'=>'queued']); }
if ($method==='GET' && preg_match('#^/v1/sms/requests/([a-f0-9-]{36})$#i',$path,$m)) { if ($device['role']!=='remote') respond(403,['error'=>'remote_required']); $q=db()->prepare('SELECT status,error,created_at FROM sms_requests WHERE id=? AND remote_device_id=? LIMIT 1'); $q->execute([$m[1],$device['id']]); $row=$q->fetch(); if (!$row) respond(404,['error'=>'request_not_found']); respond(200,['request'=>$row]); }
if ($method==='GET' && $path==='/v1/gateway/sms/next') { if ($device['role']!=='gateway') respond(403,['error'=>'gateway_required']); $pdo=db(); $pdo->beginTransaction(); $q=$pdo->prepare("SELECT r.id,r.recipient AS to_number,r.message_ciphertext AS body FROM sms_requests r JOIN device_permissions p ON p.gateway_device_id=r.gateway_device_id AND p.remote_device_id=r.remote_device_id WHERE r.gateway_device_id=? AND r.status='queued' AND p.allow_sms=1 AND p.revoked_at IS NULL ORDER BY r.created_at LIMIT 1 FOR UPDATE"); $q->execute([$device['id']]); $row=$q->fetch(); if ($row) $pdo->prepare("UPDATE sms_requests SET status='sent_to_gateway' WHERE id=? AND status='queued'")->execute([$row['id']]); $pdo->commit(); respond(200,['request'=>$row?:null]); }
if ($method==='POST' && preg_match('#^/v1/gateway/sms/([a-f0-9-]{36})/status$#i',$path,$m)) { if ($device['role']!=='gateway') respond(403,['error'=>'gateway_required']); $b=input(); $status=$b['status']??''; if (!in_array($status,['submitted','delivered','failed'],true)) respond(422,['error'=>'invalid_status']); $q=db()->prepare('UPDATE sms_requests SET status=?,error=? WHERE id=? AND gateway_device_id=?'); $q->execute([$status,substr((string)($b['error']??''),0,500),$m[1],$device['id']]); respond($q->rowCount()?200:404,['updated'=>$q->rowCount()>0]); }
if ($method==='POST' && $path==='/v1/devices/revoke-self') { db()->prepare('UPDATE devices SET revoked_at=UTC_TIMESTAMP() WHERE id=?')->execute([$device['id']]); respond(200,['revoked'=>true]); }
respond(404,['error'=>'not_found']);
