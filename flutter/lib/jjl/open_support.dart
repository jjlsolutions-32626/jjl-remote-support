// Connects the support screens to the rest of the app.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

import 'hub.dart';
import 'pc.dart';
import 'support_page.dart';

/// Sent by the tray menu. Keep in step with SUPPORT_LINK in src/jjl.rs.
const kJjlSupportLink = 'jjl-support://open';

const _tabKey = 'Get help';
const _contactOption = 'jjl-support-contact';

/// True on PCs set up by JJL's installer, where JJL controls remote access.
bool get isJjlManaged => bind.mainGetBuildinOption(key: 'jjl-managed') == 'Y';

/// Shows the support tab. A tray click can arrive while the window is still being built.
void openJjlSupport({int attempts = 20}) {
  if (!Get.isRegistered<DesktopTabController>()) {
    if (attempts > 0) {
      Timer(const Duration(milliseconds: 250), () => openJjlSupport(attempts: attempts - 1));
    }
    return;
  }
  Get.find<DesktopTabController>().add(TabInfo(
      key: _tabKey,
      label: _tabKey,
      selectedIcon: Icons.support_agent,
      unselectedIcon: Icons.support_agent_outlined,
      page: SupportPage(key: const ValueKey(_tabKey), hub: Hub(), host: _AppHost())));
}

class _AppHost implements SupportHost {
  @override
  Future<Map<String, dynamic>> diagnostics() async => collectDiagnostics(await bind.mainGetMyId());

  @override
  Future<PsResult> run(Fix fix) => runFix(fix);

  @override
  Future<String?> screenshot() async {
    await windowManager.hide();
    try {
      await Future.delayed(const Duration(milliseconds: 400));
      final r = await runPowerShell(screenshotScript, seconds: 20);
      return r.ok && r.output.startsWith('/9j/') ? r.output : null;
    } finally {
      await windowManager.show();
      await windowManager.focus();
    }
  }

  @override
  Future<String?> installedSetupCode() async {
    final r = await runPowerShell(
        r"(Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\JJL\RemoteSupport' -Name SetupCode).SetupCode",
        seconds: 15);
    return r.ok && r.output.length >= 8 ? r.output : null;
  }

  @override
  Map<String, String> loadContact() {
    try {
      return Map<String, String>.from(jsonDecode(bind.mainGetLocalOption(key: _contactOption)));
    } catch (_) {
      return {};
    }
  }

  @override
  void saveContact(Map<String, String> contact) =>
      bind.mainSetLocalOption(key: _contactOption, value: jsonEncode(contact));
}
