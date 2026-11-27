/**
 * 开发用证书生成（仅本地冒烟，产物不入仓）
 *
 * 生成两套 ECDSA P-256 自签证书：服务端（PC 角色）+ 客户端（手机角色），
 * 并把服务端证书 DER 的 base64 写到 server-der.b64，供 Dart 侧做等值固定。
 *
 * 依赖 @peculiar/x509（与 memora 主仓宿主同一套库）。默认从
 * ../memora/hosts/memora-vscode/package.json 解析；可用环境变量
 * MEMORA_CERT_DEPS 指向其他 package.json。
 *
 * 用法：node tool/dev/gen_certs.mjs [certsDir]
 */
import { createRequire } from 'node:module';
import { webcrypto, X509Certificate } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

// 依赖解析入口：优先环境变量，否则用主仓宿主的 package.json
const depsEntry = path.resolve(
  process.env.MEMORA_CERT_DEPS ?? '../memora/hosts/memora-vscode/package.json',
);
const require = createRequire(depsEntry);
require('reflect-metadata');
const { X509CertificateGenerator } = require('@peculiar/x509');

// 输出目录（默认工具目录下 certs，已被 .gitignore 忽略）
const outDir = path.resolve(process.argv[2] ?? 'tool/dev/certs');
fs.mkdirSync(outDir, { recursive: true });

// 证书有效期：只够一次本地冒烟，避免被误当长期凭据
const VALIDITY_MS = 24 * 60 * 60 * 1000;

/** base64 → PEM（64 列折行） */
function toPem(base64, label) {
  const lines = [];
  for (let i = 0; i < base64.length; i += 64) lines.push(base64.slice(i, i + 64));
  return `-----BEGIN ${label}-----\n${lines.join('\n')}\n-----END ${label}-----\n`;
}

/** 生成一对 ECDSA P-256 自签身份（证书 + 私钥） */
async function makeIdentity(cn, filePrefix) {
  const keys = await webcrypto.subtle.generateKey(
    { name: 'ECDSA', namedCurve: 'P-256' },
    true,
    ['sign', 'verify'],
  );
  const cert = await X509CertificateGenerator.createSelfSigned({
    name: `CN=${cn}`,
    keys,
    notBefore: new Date(),
    notAfter: new Date(Date.now() + VALIDITY_MS),
  });
  const pkcs8 = await webcrypto.subtle.exportKey('pkcs8', keys.privateKey);
  fs.writeFileSync(
    path.join(outDir, `${filePrefix}-key.pem`),
    toPem(Buffer.from(pkcs8).toString('base64'), 'PRIVATE KEY'),
  );
  const certPem = cert.toString();
  fs.writeFileSync(path.join(outDir, `${filePrefix}-cert.pem`), certPem);
  const parsed = new X509Certificate(certPem);
  return { der: parsed.raw, fingerprint256: parsed.fingerprint256 };
}

const server = await makeIdentity('memora-mobile-smoke-server', 'server');
const client = await makeIdentity('memora-mobile-smoke-phone', 'client');

// Dart 侧按 DER 等值固定（比 SHA-256 指纹更严格）
fs.writeFileSync(
  path.join(outDir, 'server-der.b64'),
  Buffer.from(server.der).toString('base64'),
);

console.log(
  JSON.stringify(
    {
      outDir,
      serverFp256: server.fingerprint256,
      clientFp256: client.fingerprint256,
      serverDerBytes: server.der.length,
    },
    null,
    2,
  ),
);
