import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/emulator_models.dart';
import '../services/app_controller.dart';
import '../services/netplay_service.dart';
import 'game_actions_helper.dart';

class NetplayScreen extends StatefulWidget {
  const NetplayScreen({super.key, required this.controller, this.initialGame});
  final AppController controller;
  final GameEntry? initialGame;

  @override
  State<NetplayScreen> createState() => _NetplayScreenState();
}

class _NetplayScreenState extends State<NetplayScreen> {
  final _nickCtrl = TextEditingController(text: '玩家 1');
  final _roomCtrl = TextEditingController(text: '掌機模擬器聯網房');
  final _hostIpCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '${NetplayService.defaultTcpPort}');
  final _chatCtrl = TextEditingController();
  final _pairCodeCtrl = TextEditingController();
  GameEntry? _selectedGame;

  @override
  void initState() {
    super.initState();
    _selectedGame = widget.initialGame ??
        (widget.controller.games.isNotEmpty ? widget.controller.games.first : null);
    if (!widget.controller.netplayService.isConnected) {
      widget.controller.netplayService.startLanDiscovery();
    }
  }

  @override
  void dispose() {
    _nickCtrl.dispose();
    _roomCtrl.dispose();
    _hostIpCtrl.dispose();
    _portCtrl.dispose();
    _chatCtrl.dispose();
    _pairCodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _startHost() async {
    final port = int.tryParse(_portCtrl.text.trim()) ?? NetplayService.defaultTcpPort;
    final res = await widget.controller.netplayService.startHost(
      nickname: _nickCtrl.text,
      room: _roomCtrl.text,
      gameTitle: _selectedGame?.title ?? '',
      consoleId: _selectedGame?.consoleId ?? '',
      romHash: _selectedGame?.romHash ?? '',
      port: port,
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  Future<void> _joinRoom(String ip, int port) async {
    if (ip.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請先輸入房主 IP 位址或點擊下方自動偵測到的區域網房間')),
      );
      return;
    }
    if (_pairCodeCtrl.text.trim().length != 6) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請輸入房主畫面上顯示的 6 位數配對碼')),
      );
      return;
    }
    final res = await widget.controller.netplayService.joinRoom(
      host: ip,
      port: port,
      nickname: _nickCtrl.text,
      pairingCode: _pairCodeCtrl.text,
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final net = widget.controller.netplayService;
    return AnimatedBuilder(
      animation: net,
      builder: (context, _) {
        final rooms = net.discoveredRooms.values.toList();
        return Scaffold(
          appBar: AppBar(
            title: const Text('多人聯網對戰 (LAN / 直連 IP)'),
            actions: [
              if (!net.isConnected)
                IconButton(
                  tooltip: '重新掃描區域網房間',
                  onPressed: () => net.startLanDiscovery(),
                  icon: const Icon(Icons.radar_rounded),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Status Header
              Card(
                color: net.isConnected
                    ? Colors.green.withValues(alpha: 0.14)
                    : Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.3),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            net.isConnected ? Icons.wifi_tethering_rounded : Icons.hub_outlined,
                            color: net.isConnected
                                ? Colors.green
                                : Theme.of(context).colorScheme.primary,
                            size: 28,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  net.role == NetplayRole.host
                                      ? '房主模式 (1P) · ${net.roomName}'
                                      : net.role == NetplayRole.client
                                          ? '已加入房間 (${net.assignedPort + 1}P) · ${net.roomName}'
                                          : '跨裝置多人聯網（Android 手機／平板 ↔ Win11 電腦）',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  net.statusMessage,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (net.isConnected) ...[
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (net.hostAddress != null)
                              FilledButton.tonalIcon(
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(text: '${net.hostAddress}:${net.tcpPort}'),
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('已複製房主連線位址')),
                                  );
                                },
                                icon: const Icon(Icons.copy_rounded, size: 16),
                                label: Text('複製位址 ${net.hostAddress}:${net.tcpPort}'),
                              ),
                            if (_selectedGame != null)
                              FilledButton.icon(
                                onPressed: () => launchGameWithDiagnostics(
                                  context,
                                  widget.controller,
                                  _selectedGame!,
                                ),
                                icon: const Icon(Icons.sports_esports_rounded, size: 18),
                                label: Text('進入遊戲 (${net.assignedPort + 1}P)'),
                              ),
                            OutlinedButton.icon(
                              onPressed: () => net.disconnect(),
                              icon: const Icon(Icons.link_off_rounded, size: 16),
                              label: const Text('離開房間'),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),

              if (!net.isConnected) ...[
                // Profile & Game Selector
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '玩家設定與聯網遊戲',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _nickCtrl,
                          decoration: const InputDecoration(
                            labelText: '玩家暱稱',
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (widget.controller.games.isNotEmpty)
                          DropdownButtonFormField<GameEntry>(
                            initialValue: _selectedGame,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: '選擇要聯網的遊戲（雙方需有相同 ROM）',
                              isDense: true,
                            ),
                            items: widget.controller.games
                                .map((g) => DropdownMenuItem(
                                      value: g,
                                      child: Text(
                                        '${g.title} (${g.consoleId.toUpperCase()})',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ))
                                .toList(),
                            onChanged: (g) => setState(() => _selectedGame = g),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Host Room Card
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '建立房間（當房主 1P，支援 2P–4P 同時連線）',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _roomCtrl,
                                decoration: const InputDecoration(
                                  labelText: '房間名稱',
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _portCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: '連接埠',
                                  isDense: true,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _startHost,
                            icon: const Icon(Icons.add_circle_outline_rounded),
                            label: const Text('建立聯網房間（房主 1P）'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Auto-discovered LAN Rooms + Direct IP Join
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '加入房間（自動偵測同 Wi-Fi 房間，或手動輸入 IP）',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        const SizedBox(height: 8),
                        if (rooms.isEmpty)
                          Text(
                            '正在監聽同 Wi-Fi 區域網內的房主廣播（UDP 55436）...\n若跨網段／使用虛擬區域網（Tailscale / ZeroTier），請直接輸入房主 IP：',
                            style: Theme.of(context).textTheme.bodySmall,
                          )
                        else
                          ...rooms.map((r) => ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: const CircleAvatar(
                                  child: Icon(Icons.wifi_rounded),
                                ),
                                title: Text('${r.roomName} (${r.playerCount}/4 人)'),
                                subtitle: Text(
                                  '${r.hostIp}:${r.port}${r.gameTitle.isNotEmpty ? " · ${r.gameTitle}" : ""}',
                                ),
                                trailing: FilledButton(
                                  onPressed: () => _joinRoom(r.hostIp, r.port),
                                  child: const Text('加入'),
                                ),
                              )),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _pairCodeCtrl,
                          keyboardType: TextInputType.number,
                          maxLength: 6,
                          decoration: const InputDecoration(
                            labelText: '房主配對碼（6 位數，房主畫面顯示）',
                            isDense: true,
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _hostIpCtrl,
                                decoration: const InputDecoration(
                                  labelText: '房主 IP 位址（例如 192.168.1.105）',
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonal(
                              onPressed: () {
                                final port = int.tryParse(_portCtrl.text.trim()) ??
                                    NetplayService.defaultTcpPort;
                                _joinRoom(_hostIpCtrl.text, port);
                              },
                              child: const Text('直連加入'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ] else ...[
                // Connected Room Peers & Chat
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '房間成員 (${net.peers.length} / 4)',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 6),
                        ...net.peers.map((p) => ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: CircleAvatar(
                                radius: 14,
                                child: Text('${p.playerPort + 1}P',
                                    style: const TextStyle(fontSize: 11)),
                              ),
                              title: Text(p.nickname),
                              subtitle: Text(p.address),
                            )),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('聯網頻道與狀態紀錄', style: TextStyle(fontWeight: FontWeight.bold)),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _chatCtrl,
                                decoration: const InputDecoration(
                                  hintText: '輸入訊息發送給房間內玩家...',
                                  isDense: true,
                                ),
                                onSubmitted: (v) {
                                  net.sendChat(v);
                                  _chatCtrl.clear();
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: () {
                                net.sendChat(_chatCtrl.text);
                                _chatCtrl.clear();
                              },
                              child: const Text('發送'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (net.chatLogs.isEmpty)
                          const Text('尚無訊息')
                        else
                          ...net.chatLogs.take(20).map((line) => Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Text(line, style: const TextStyle(fontSize: 12)),
                              )),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
