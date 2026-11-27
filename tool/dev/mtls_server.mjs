/**
 * 开发用 mTLS 服务端（PC 角色，仅本地冒烟）
 *
 * 要求客户端证书：requestCert + rejectUnauthorized，ca 直接用客户端自签证书。
 * 打印协商出的 TLS 版本与对端证书指纹（证据），握手失败时打印 tlsClientError。
 *
 * 用法：node tool/dev/mtls_server.mjs [certsDir] [port]
 */
import https from 'node:https';
import fs from 'node:fs';
import path from 'node:path';

const dir = path.resolve(process.argv[2] ?? 'tool/dev/certs');
const port = Number(process.argv[3] ?? 0);

const server = https.createServer(
  {
    key: fs.readFileSync(path.join(dir, 'server-key.pem')),
    cert: fs.readFileSync(path.join(dir, 'server-cert.pem')),
    // 自签客户端证书直接作为受信 CA（等价于「指纹固定」）
    ca: [fs.readFileSync(path.join(dir, 'client-cert.pem'))],
    requestCert: true,
    rejectUnauthorized: true,
    minVersion: 'TLSv1.2',
  },
  (_req, res) => {
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ ok: true, from: 'memora-mobile-smoke-server' }));
  },
);

server.on('secureConnection', (socket) => {
  const peer = socket.getPeerCertificate();
  console.log(
    'HANDSHAKE ' +
      JSON.stringify({
        tls: socket.getProtocol(),
        peerCN: peer && peer.subject ? peer.subject.CN : null,
        peerFp256: peer ? peer.fingerprint256 : null,
      }),
  );
});

server.on('tlsClientError', (err) => {
  console.log(
    'TLS_CLIENT_ERROR ' +
      JSON.stringify({ code: err.code ?? null, message: err.message }),
  );
});

server.listen(port, '127.0.0.1', () => {
  console.log('READY ' + server.address().port);
});
