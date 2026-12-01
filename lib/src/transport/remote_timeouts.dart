// 远程连接时限的单一真源（连接阶段 / 人工批准阶段 / 多端点预算）
//
// 为什么单独一个文件：手机首装失败的直接成因就是「两种性质完全不同的等待共用一个时限」——
// TCP/TLS 建连是网络耗时（几秒内该有结论），而首次配对的 hello 应答要等 PC 用户
// 看见弹窗、核对指纹、点「允许」（几十秒到两分钟都合理）。把两者写在同一处，
// `BridgeClient` 与 `BridgeConnectionController` 才不会各自塞魔数、再各自漂移。

/// 连接阶段上限：TCP/TLS 建连 + 非配对场景的 hello 应答。
///
/// 未配对场景**不**用它等待 hello 应答（见 [remoteApprovalPhaseTimeout]）。
const Duration remoteConnectPhaseTimeout = Duration(seconds: 4);

/// 首次配对的批准阶段上限：hello 已带一次性口令发出，等 PC 人工点击弹窗。
///
/// 与连接时限分开而不是简单加大 4 秒：无限放大连接时限会让「拨不通的地址」
/// 每个都白等两分钟；只要拿到 socket，批准等待就该有独立预算。
const Duration remoteApprovalPhaseTimeout = Duration(minutes: 2);

/// 已配对设备的单端点总预算（建连 + 握手 + 取会话列表共享）。
const Duration remoteEndpointTotalBudget = Duration(seconds: 12);

/// 首次配对的多端点总预算（含一次人工批准 + 一次会话列表）。
///
/// 批准本身可能吃掉 [remoteApprovalPhaseTimeout]，总预算必须把它包进去，
/// 否则「连上了、也批准了」却因为没有剩余时间取列表而前功尽弃。
const Duration remotePairingTotalBudget = Duration(minutes: 3);
