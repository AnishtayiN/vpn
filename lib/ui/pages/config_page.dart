import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../../data/countries.dart';
import '../../l10n/strings.dart';
import '../../models/settings.dart';
import '../../services/core_args.dart';
import '../../services/ios_policy.dart';
import '../../services/split.dart';
import '../../services/license_service.dart';
import '../../services/vpn_controller.dart';
import '../../services/xray_engine.dart';
import '../../theme/voidrau_theme.dart';
import '../widgets/country_picker.dart';
import '../widgets/mode_cards.dart';
import 'country_picker_screen.dart';
import 'split_page.dart';

class ConfigPage extends StatefulWidget {
  const ConfigPage({super.key, required this.controller, this.onShowSplit});
  final VpnController controller;

  /// Switches the shell to the existing Split tab. Null when the page is
  /// used standalone, in which case the split button pushes the page.
  final VoidCallback? onShowSplit;

  @override
  State<ConfigPage> createState() => _ConfigPageState();
}

class _ConfigPageState extends State<ConfigPage> {
  // Improvement 8: collapsible sections. Advanced starts collapsed — it is
  // the rarely-touched set; the rest start open so first launch still shows
  // the settings that matter.
  bool _xrayOpen = true;
  bool _connectionOpen = true;
  bool _exitOpen = true;
  bool _hopOpen = true;
  bool _advancedOpen = false;

  /// m27: text fields mutate the settings on every keystroke but only
  /// persist 600 ms after the last one, so a half-typed value can never be
  /// lost by a rebuild and the disk is not written on every character.
  Timer? _persistDebounce;

  @override
  void dispose() {
    // Flush a pending edit instead of dropping it with the timer.
    if (_persistDebounce?.isActive ?? false) {
      _persistDebounce!.cancel();
      widget.controller.persist();
    }
    super.dispose();
  }

  void _persistNow() {
    _persistDebounce?.cancel();
    widget.controller.persist();
  }

  void _persistSoon() {
    _persistDebounce?.cancel();
    _persistDebounce =
        Timer(const Duration(milliseconds: 600), () => widget.controller.persist());
  }

  void _openCountryPicker(CountryPickerEngine engine) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CountryPickerScreen(
          controller: widget.controller,
          engine: engine,
        ),
      ),
    );
  }

  /// M2: reset asks first, and the Xray/Worker wiring survives it. The old
  /// reset replaced the whole settings object with no confirmation, wiping
  /// the Worker domain, UUID and token, the WARP registration, chain proxies
  /// and the exit/split rules — settings that take real work to re-enter.
  Future<void> _reset() async {
    final c = widget.controller;
    final s = c.s;
    final st = c.settings;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.resetConfirmTitle),
        content: Text(s.resetConfirmBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(s.reset),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final keep = VpnSettings(
      theme: st.theme,
      language: st.language,
      orbStyle: st.orbStyle,
    )
      ..workerDomain = st.workerDomain
      ..workerScriptName = st.workerScriptName
      ..workerAccountId = st.workerAccountId
      ..workerDeployed = st.workerDeployed
      ..workerFallback = st.workerFallback
      ..workerProxyIps = st.workerProxyIps
      ..warpRegistered = st.warpRegistered
      ..warpEndpoints = st.warpEndpoints
      ..xrayMode = st.xrayMode
      ..xrayVariant = st.xrayVariant
      ..serverlessFragment = st.serverlessFragment
      ..serverlessNoise = st.serverlessNoise
      ..xrayChainProxies = st.xrayChainProxies
      ..xrayChainExitId = st.xrayChainExitId;
    c.settings = keep;
    unawaited(c.persist());
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(s.resetDone)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final s = c.s;
    final st = c.settings;
    // True while Xray is the engine a (re)connect takes: Aether-only
    // settings below (protocol, exit filter, second hop) are greyed out.
    final xray = c.useXray;
    // Trial/referral users get a read-only settings page; only paid
    // licenses may change the config (user request).
    final locked = !LicenseService.instance.isPaid;

    // m28: the whole list used to sit under one AbsorbPointer, which
    // swallowed scroll drags for trial users. The list itself stays
    // scrollable now; each section's controls are individually inert when
    // locked (IgnorePointer on the section body — hit-test transparent, so
    // drags still reach the ListView), while the section headers stay
    // tappable so locked users can at least view their settings.
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
      children: [
        if (locked)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              s.settingsLocked,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (Platform.isIOS)
          Text(IosPolicy.help(s.isFa),
              style:
                  TextStyle(color: VoidrauTheme.mutedOf(context), height: 1.5)),
        // Improvement 8: Xray at the top (improvement 4's shared
        // mode cards, same widget as Connect and Settings).
        if (XrayEngine.supported)
          _section(
            title: s.xrayTitle,
            open: _xrayOpen,
            locked: locked,
            onToggle: (v) => setState(() => _xrayOpen = v),
            children: [
              XrayModeCards(
                mode: st.xrayMode,
                enabled: !locked,
                onChanged: (mode) {
                  st.xrayMode = mode;
                  c.persist();
                },
              ),
            ],
          ),
        _section(
          title: s.sectionConnection,
          open: _connectionOpen,
          locked: locked,
          onToggle: (v) => setState(() => _connectionOpen = v),
          children: _connectionChildren(c, s, st, xray),
        ),
        _section(
          title: s.sectionExitCountry,
          open: _exitOpen,
          locked: locked,
          onToggle: (v) => setState(() => _exitOpen = v),
          children: _exitChildren(c, s, st, xray),
        ),
        // Aether-only settings (standalone mode + second hop): greyed out
        // while Xray is the selected engine — Xray never reads them.
        if (!Platform.isIOS)
          _section(
            title: s.secondHop,
            open: _hopOpen,
            locked: locked,
            onToggle: (v) => setState(() => _hopOpen = v),
            children: _hopChildren(c, s, st, xray),
          ),
        _section(
          title: s.advanced,
          open: _advancedOpen,
          locked: locked,
          onToggle: (v) => setState(() => _advancedOpen = v),
          children: _advancedChildren(c, s, st),
        ),
        const SizedBox(height: 18),
        OutlinedButton(
          onPressed: locked ? null : _reset,
          child: Text(s.reset),
        ),
      ],
    );
  }

  List<Widget> _connectionChildren(
      VpnController c, S s, VpnSettings st, bool xray) {
    return [
      _label(s.mode),
      _seg(st.mode.name, {
        'vpn': s.deviceVpn,
        if (!Platform.isIOS) 'proxy': s.socksProxy,
      }, (v) {
        st.mode = v == 'vpn' ? ConnectionMode.vpn : ConnectionMode.proxy;
        c.persist();
      }, enabled: !xray),
      _label(s.protocol),
      ProtocolCards(
        protocol: st.protocol,
        enabled: !xray,
        onChanged: (p) {
          st.protocol = p;
          c.persist();
        },
      ),
      _label(s.scan),
      _dropdown(
        st.scan.name,
        {
          'turbo': s.scanTurbo,
          'balanced': s.scanBalanced,
          'thorough': s.scanThorough,
          'stealth': s.scanStealth,
          'ironclad': s.scanIronclad,
        },
        (v) {
          st.scan = ScanMode.values.firstWhere((e) => e.name == v);
          c.persist();
        },
      ),
      _label(s.obfuscation),
      _dropdown(st.obfuscation, const {
        'auto': 'auto',
        'firewall': 'firewall',
        'gfw': 'gfw',
        'balanced': 'balanced',
        'aggressive': 'aggressive',
        'light': 'light',
        'off': 'off',
      }, (v) {
        st.obfuscation = v;
        c.persist();
      }),
      if (st.protocol == Protocol.masque ||
          st.protocol == Protocol.mim ||
          st.protocol == Protocol.smart) ...[
        _label(s.transport),
        _seg(st.transport.name, const {'h3': 'HTTP/3', 'h2': 'HTTP/2'}, (v) {
          st.transport = v == 'h2' ? MasqueTransport.h2 : MasqueTransport.h3;
          c.persist();
        }, enabled: !xray),
      ],
      // A reverse hop only speaks TCP: the core refuses WireGuard and runs
      // MASQUE over HTTP/2, so the protocol picker above is not what runs.
      // Say so here instead of letting the user believe WireGuard was used.
      if (CoreLaunch.isReverseHop(st) && !xray)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(s.reverseForcesMasque,
              style: TextStyle(
                  color: VoidrauTheme.mutedOf(context), fontSize: 12)),
        ),
      _label(s.ipVersion),
      _seg(st.ipVersion.name, const {
        'v4': 'IPv4',
        'v6': 'IPv6',
        'dual': 'Dual',
      }, (v) {
        st.ipVersion = IpVersion.values.firstWhere((e) => e.name == v);
        c.persist();
      }),
      _label(s.endpoint),
      _SyncedTextField(
        value: st.endpoint,
        hintText: s.endpointAuto,
        onChanged: (v) {
          st.endpoint = v;
          _persistSoon();
        },
        onSubmitted: _persistNow,
      ),
      // Aether 2.5.0: handshake-via (h3 only; Smart Connect's last rung).
      if (!Platform.isIOS) ...[
        _label(s.handshakeVia),
        Text(s.handshakeViaHelp,
            style: TextStyle(
                color: VoidrauTheme.mutedOf(context), fontSize: 12)),
        const SizedBox(height: 8),
        _dropdown(
          st.handshakeVia.isEmpty ? 'off' : st.handshakeVia,
          {
            'off': s.off,
            for (final cc in const ['DE', 'NL', 'GB', 'FI', 'US', 'SE', 'CH', 'AT', 'FR', 'PL'])
              cc: '${countryLabel(cc, fa: s.isFa)} ($cc)',
          },
          (v) {
            st.handshakeVia = v == 'off' ? '' : v;
            c.persist();
          },
        ),
      ],
      // Aether 2.5.0: gool NAT64 exit (gool/smart only).
      if (st.protocol == Protocol.gool ||
          st.protocol == Protocol.smart) ...[
        _label(s.goolNat64),
        Text(s.goolNat64Help,
            style: TextStyle(
                color: VoidrauTheme.mutedOf(context), fontSize: 12)),
        const SizedBox(height: 8),
        _seg(st.goolNat64, {
          'auto': s.nat64Auto,
          'NL': 'NL',
          'GB': 'GB',
          'FI': 'FI',
          'US': 'US',
          'off': s.off,
        }, (v) {
          st.goolNat64 = v;
          c.persist();
        }, wrap: true),
      ],
      // Aether 2.5.0: h3 opener + multi-SNI (MASQUE family / smart).
      if (st.protocol == Protocol.masque ||
          st.protocol == Protocol.mim ||
          st.protocol == Protocol.gool ||
          st.protocol == Protocol.smart) ...[
        _label(s.opener),
        Text(s.openerHelp,
            style: TextStyle(
                color: VoidrauTheme.mutedOf(context), fontSize: 12)),
        const SizedBox(height: 8),
        _seg(st.opener, {
          'auto': s.openerAuto,
          'stun': s.openerStun,
          'quic-v2': s.openerQuicV2,
          'off': s.off,
        }, (v) {
          st.opener = v;
          c.persist();
        }, wrap: true),
        _label(s.masqueSni),
        _SyncedTextField(
          value: st.masqueSni.join(', '),
          helperText: s.masqueSniHelp,
          onChanged: (v) {
            st.masqueSni = v.split(',');
            _persistSoon();
          },
          onSubmitted: _persistNow,
        ),
      ],
    ];
  }

  List<Widget> _exitChildren(
      VpnController c, S s, VpnSettings st, bool xray) {
    return [
      _label(s.exitFilter),
      Text(s.exitFilterHelp,
          style:
              TextStyle(color: VoidrauTheme.mutedOf(context), fontSize: 12)),
      const SizedBox(height: 8),
      _seg(st.exitFilter.name, {
        'off': s.exitOff,
        'nonIran': s.exitNonIran,
        'preferred': s.exitPreferred,
      }, (v) {
        st.exitFilter = ExitFilter.values.firstWhere((e) => e.name == v);
        // Choosing a rule by hand is also the way out of the pause the
        // one-tap answer left behind.
        st.exitRulePaused = false;
        c.persist();
      }, wrap: true, enabled: !xray),
      if (st.exitFilter == ExitFilter.preferred) ...[
        _label(s.exitPreferredCountries),
        CountryPickerRow(
          fa: s.isFa,
          enabled: !xray,
          selected: st.exitPreferred,
          onChanged: (v) {
            st.exitPreferred = v;
            c.persist();
          },
        ),
      ],
      if (st.exitRulePaused)
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 2),
          child: Text(
            s.exitPausedBody,
            style:
                const TextStyle(color: VoidrauColors.coral, fontSize: 12),
          ),
        ),
      if (st.exitFilter != ExitFilter.off) ...[
        _label(s.exitBlockedCountries),
        CountryPickerRow(
          fa: s.isFa,
          enabled: !xray,
          selected: st.exitBlocked,
          onChanged: (v) {
            st.exitBlocked = v;
            c.persist();
          },
        ),
        _label(s.exitAskAfter),
        _SyncedNumberField(
          value: (st.exitAskAfter / 60).round(),
          min: 1,
          max: 9999,
          enabled: !xray,
          isFa: s.isFa,
          helperText: s.exitPromptTitle(c.exitFilterLabel),
          onChanged: (v) => st.exitAskAfter = v * 60,
          onPersistSoon: _persistSoon,
          onPersistNow: _persistNow,
        ),
      ],
      const SizedBox(height: 12),
      SwitchListTile(
        value: st.coreExitLoc,
        title: Text(s.exitLock),
        subtitle: Text(s.exitLockHelp),
        onChanged: xray
            ? null
            : (v) {
                st.coreExitLoc = v;
                c.persist();
              },
      ),
    ];
  }

  List<Widget> _hopChildren(VpnController c, S s, VpnSettings st, bool xray) {
    return [
      _disabledWhen(
        xray,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Standalone top-level modes: plain Psiphon or plain Tor on the
            // proxy port, with no WARP underneath. They reuse the existing
            // standalone env (AETHER_PSIPHON* / AETHER_TOR*) — no new core
            // variables. The region/country fields below (in the second-hop
            // section) already appear for these modes, so they are not
            // duplicated here. This is the connection mode itself, so it
            // carries that label — the same words the Connect page shows.
            _label(s.connectionMode),
            Text(s.standaloneHelp,
                style: TextStyle(
                    color: VoidrauTheme.mutedOf(context), fontSize: 12)),
            const SizedBox(height: 8),
            _seg(
              st.standaloneMode.name,
              {
                'standard': s.standaloneStandard,
                'psiphonOnly': s.hopPsiphonOnly,
                'torOnly': s.hopTorOnly,
              },
              (v) {
                // Separate field from the second hop below: 'standard' only
                // clears the standalone mode; a second hop stays untouched.
                st.standaloneMode =
                    StandaloneMode.values.firstWhere((e) => e.name == v);
                c.persist();
              },
              wrap: true,
            ),
            if (st.standaloneMode == StandaloneMode.torOnly) ...[
              const SizedBox(height: 8),
              Text(s.standaloneTorHeavy,
                  style: TextStyle(
                      color: VoidrauTheme.mutedOf(context), fontSize: 12)),
            ],
            if (st.isStandaloneHop && !CoreLaunch.standaloneHopVerified) ...[
              const SizedBox(height: 8),
              Text(s.standaloneUnverified,
                  style: const TextStyle(
                      color: VoidrauColors.coral, fontSize: 12)),
            ],
            if (st.isStandaloneHop) ...[
              const SizedBox(height: 8),
              Text(s.standaloneSlow,
                  style: TextStyle(
                      color: VoidrauTheme.mutedOf(context), fontSize: 12)),
            ],
            _label(s.secondHop),
            Text(s.secondHopHelp,
                style: TextStyle(
                    color: VoidrauTheme.mutedOf(context), fontSize: 12)),
            const SizedBox(height: 8),
            // A standalone mode has no WARP underneath to carry a second hop
            // through, so the hop below is silently ignored while one is set.
            // Grey it out and say so instead of letting the user pick a hop
            // that will never run.
            if (st.isStandaloneHop)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(s.hopIgnoredNote,
                    style: TextStyle(
                        color: VoidrauTheme.mutedOf(context), fontSize: 12)),
              ),
            _disabledWhen(
              st.isStandaloneHop,
              _seg(st.secondHop.name, {
                'off': s.hopOff,
                'psiphon': s.hopPsiphon,
                'psiphonReverse': s.hopPsiphonReverse,
                'tor': s.hopTor,
                'torReverse': s.hopTorReverse,
              }, (v) {
                st.secondHop =
                    SecondHop.values.firstWhere((e) => e.name == v);
                c.persist();
              }, wrap: true),
            ),
            if (st.secondHop != SecondHop.off || st.isStandaloneHop) ...[
              if (CoreLaunch.isPsiphon(st)) ...[
                _label(s.hopRegion),
                if (st.isReverseHop)
                  // Reverse: the tunnel is dialled through Psiphon and the
                  // exit stays WARP, so a picked country cannot be the
                  // egress. No picker — the note, and the CDN switch below
                  // stays (it is about the hop's transport, not its exit).
                  Text(
                    s.hopReverseNote(st.hopName),
                    style: TextStyle(
                        color: VoidrauTheme.mutedOf(context), fontSize: 12),
                  )
                else ...[
                  // The old free-text field is gone: a mistyped code
                  // ("Germany" → "GERMANY") was passed to the core and silently
                  // ignored, with no feedback. The picker only ever writes a
                  // valid 2-letter code (or '' for automatic).
                  CountryPickerEntryRow(
                    label: '',
                    display: st.psiphonRegion.isEmpty
                        ? s.countryAutomatic
                        : countryLabel(st.psiphonRegion, fa: s.isFa),
                    code: st.psiphonRegion,
                    onTap: () => _openCountryPicker(
                      CountryPickerEngine.psiphon,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    st.isStandaloneHop
                        ? s.hopTopologyOnly(st.hopName)
                        : s.hopTopologyChain(st.hopName),
                    style: TextStyle(
                        color: VoidrauTheme.mutedOf(context), fontSize: 12),
                  ),
                ],
                SwitchListTile(
                  value: st.psiphonCdn,
                  title: Text(s.hopCdn),
                  onChanged: (v) {
                    st.psiphonCdn = v;
                    c.persist();
                  },
                ),
              ] else ...[
                _label(s.torExitCountry),
                if (st.isReverseHop)
                  // Reverse: same as Psiphon above — the exit stays WARP.
                  // The BridgeDB field below stays: bridges are about
                  // reaching Tor, not about its exit country.
                  Text(
                    s.hopReverseNote(st.hopName),
                    style: TextStyle(
                        color: VoidrauTheme.mutedOf(context), fontSize: 12),
                  )
                else ...[
                  // UAC's 3-way Tor exit choice: Automatic (Tor picks), Fastest
                  // nearby (DE · NL · CH …), or a pinned country (opens the
                  // picker). A pinned country is enforced by the exit-country
                  // search — Tor has no core-side exit control — so the note
                  // below says plainly that it reconnects and can take minutes.
                  _seg(
                    st.torExitCountry.isNotEmpty
                        ? 'country'
                        : (st.torFastExit ? 'fast' : 'auto'),
                    {
                      'auto': s.countryAutomatic,
                      'fast': s.torExitFast,
                      'country': st.torExitCountry.isEmpty
                          ? s.countryChoose
                          : countryLabel(st.torExitCountry, fa: s.isFa),
                    },
                    (v) async {
                      if (v == 'country') {
                        _openCountryPicker(CountryPickerEngine.tor);
                        return;
                      }
                      st.torFastExit = v == 'fast';
                      st.torExitCountry = '';
                      st.torExitStrict = true;
                      await c.persist();
                      if (!mounted) return;
                      if (c.snapshot.isActive || c.busy) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(s.countryReconnecting(
                              v == 'fast'
                                  ? s.torExitFast
                                  : s.countryAutomatic,
                            )),
                          ),
                        );
                        unawaited(c.redial());
                      }
                      setState(() {});
                    },
                    wrap: true,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    st.isStandaloneHop
                        ? s.hopTopologyOnly(st.hopName)
                        : s.hopTopologyChain(st.hopName),
                    style: TextStyle(
                        color: VoidrauTheme.mutedOf(context), fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    s.torExitNote,
                    style: TextStyle(
                      color: VoidrauTheme.mutedOf(context),
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                _label(s.torCountry),
                _SyncedTextField(
                  value: st.torCountry,
                  helperText: s.torCountryHelp,
                  onChanged: (v) {
                    st.torCountry = v;
                    _persistSoon();
                  },
                  onSubmitted: _persistNow,
                ),
                // Aether 2.5.0 (#164): Tor through a local
                // password-authenticated SOCKS5 proxy. Shown redacted
                // after save; the password lives in secure storage.
                _label(s.torUpstream),
                _SyncedTextField(
                  value: VpnSettings.redactedTorUpstream(
                      st.torUpstreamProxy),
                  helperText: s.torUpstreamHelp,
                  onChanged: (v) {
                    st.torUpstreamProxy = v.trim();
                    _persistSoon();
                  },
                  onSubmitted: _persistNow,
                ),
              ],
              SwitchListTile(
                value: st.hopHttp,
                title: Text(s.hopHttp),
                subtitle: Text(s.hopHttpHelp),
                onChanged: (v) {
                  st.hopHttp = v;
                  c.persist();
                },
              ),
            ],
          ],
        ),
      ),
    ];
  }

  List<Widget> _advancedChildren(VpnController c, S s, VpnSettings st) {
    return [
      SwitchListTile(
        value: st.quickReconnect,
        title: Text(s.autoReconnect),
        subtitle: Text(s.autoReconnectHelp),
        onChanged: (v) {
          st.quickReconnect = v;
          c.persist();
        },
      ),
      SwitchListTile(
        value: st.fragment,
        title: Text(s.fragment),
        subtitle: Text(s.fragmentHelp),
        onChanged: (v) {
          st.fragment = v;
          c.persist();
        },
      ),
      SwitchListTile(
        value: st.autoConnect,
        title: Text(s.autoConnect),
        onChanged: (v) {
          st.autoConnect = v;
          c.persist();
        },
      ),
      SwitchListTile(
        value: st.killSwitch,
        title: Text(s.killSwitch),
        subtitle: Text(Platform.isIOS
            ? (s.isFa
                ? 'محدودکردن مسیرها با API سیستم؛ نه Always-On و نه تضمین حفاظت بین توقف و اتصال دوباره.'
                : 'System route enforcement; not Always-On or guaranteed protection between stop and restart.')
            : s.killSwitchHelp),
        onChanged: (v) {
          st.killSwitch = v;
          c.persist();
        },
      ),
      if (!Platform.isIOS)
        SwitchListTile(
          value: st.privateDns,
          title: Text(s.privateDns),
          onChanged: (v) {
            st.privateDns = v;
            c.persist();
          },
        ),
      if (!Platform.isIOS)
        SwitchListTile(
          value: st.lanShare,
          title: Text(s.lanShare),
          subtitle: Text(s.lanShareHelp),
          onChanged: (v) {
            st.lanShare = v;
            c.persist();
          },
        ),
      _label(s.splitTitle),
      Text(s.splitHelp,
          style:
              TextStyle(color: VoidrauTheme.mutedOf(context), fontSize: 12)),
      const SizedBox(height: 8),
      if (Platform.isAndroid)
        _seg(st.splitMode.name, {
          'off': s.splitOff,
          'include': s.splitInclude,
          'exclude': s.splitExclude,
        }, (v) {
          st.splitMode = SplitMode.values.firstWhere((e) => e.name == v);
          c.persist();
          c.notifyToast(s.splitApplied);
        }, wrap: true),
      if (SplitRules.summary(st, fa: s.isFa, android: Platform.isAndroid)
          .isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(
          SplitRules.summary(st, fa: s.isFa, android: Platform.isAndroid),
          style: const TextStyle(color: VoidrauColors.cyan, fontSize: 12),
        ),
      ],
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: OutlinedButton.icon(
          // Split already has its own tab in the shell; pushing a second
          // copy here stacked two SplitPages with diverging state.
          onPressed: widget.onShowSplit ??
              () => Navigator.of(context).push(
                    MaterialPageRoute(
                        builder: (_) => SplitPage(controller: c)),
                  ),
          icon: const Icon(Icons.alt_route_rounded, size: 18),
          label: Text(s.splitTitle),
        ),
      ),
      if (st.lanShare)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: SelectableText(
            c.lanEndpoint == null
                ? '${s.lanAddress}: ${st.socksBind} → LAN ${st.socksPort + 1}'
                : '${s.lanAddress}: ${c.lanEndpoint}\n${s.lanUser}: ${c.lanUser}\n${s.lanPass}: ${c.lanPass}',
            style: TextStyle(
                color: VoidrauTheme.mutedOf(context), height: 1.4),
          ),
        ),
      SwitchListTile(
        value: st.bypassLan,
        title: Text(s.bypassLan),
        subtitle: Text(s.bypassLanHelp),
        onChanged: (v) {
          st.bypassLan = v;
          c.persist();
        },
      ),
      SwitchListTile(
        value: st.ipv6Tunnel,
        title: Text(s.ipv6Tunnel),
        onChanged: (v) {
          st.ipv6Tunnel = v;
          c.persist();
        },
      ),
      SwitchListTile(
        value: st.watchdog,
        title: Text(s.watchdog),
        subtitle: Text(s.watchdogHelp),
        onChanged: (v) {
          st.watchdog = v;
          c.persist();
        },
      ),
      SwitchListTile(
        value: st.httpProxy,
        title: Text(s.httpProxy),
        subtitle: Text(s.httpProxyHelp),
        onChanged: (v) {
          st.httpProxy = v;
          c.persist();
        },
      ),
      _label(s.socksPort),
      _SyncedNumberField(
        value: st.socksPort,
        min: 1024,
        max: 65535,
        isFa: s.isFa,
        onChanged: (v) => st.socksPort = v,
        onPersistSoon: _persistSoon,
        onPersistNow: _persistNow,
      ),
      _label(s.keepalive),
      _SyncedNumberField(
        value: st.keepalive,
        min: 1,
        max: 3600,
        isFa: s.isFa,
        onChanged: (v) => st.keepalive = v,
        onPersistSoon: _persistSoon,
        onPersistNow: _persistNow,
      ),
      _label(s.tunMtu),
      _SyncedNumberField(
        value: st.tunMtu,
        min: 576,
        max: 65535,
        isFa: s.isFa,
        helperText: s.mtuHelp,
        onChanged: (v) => st.tunMtu = v,
        onPersistSoon: _persistSoon,
        onPersistNow: _persistNow,
      ),
      _label(s.logLevel),
      _dropdown(st.logLevel, const {
        'error': 'error',
        'warn': 'warn',
        'info': 'info',
        'debug': 'debug',
        'trace': 'trace',
      }, (v) {
        st.logLevel = v;
        c.persist();
      }),
      _label(s.stallTimeout),
      _SyncedNumberField(
        value: st.stallTimeout,
        min: 15,
        max: 600,
        isFa: s.isFa,
        onChanged: (v) => st.stallTimeout = v,
        onPersistSoon: _persistSoon,
        onPersistNow: _persistNow,
      ),
    ];
  }

  /// A collapsible section header (improvement 8). The header itself stays
  /// tappable even when [locked] — only the body is inert — so trial users
  /// can still open a section and read their settings.
  Widget _section({
    required String title,
    required bool open,
    required ValueChanged<bool> onToggle,
    required List<Widget> children,
    bool locked = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => onToggle(!open),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 15)),
                ),
                AnimatedRotation(
                  turns: open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: const Icon(Icons.expand_more, size: 22),
                ),
              ],
            ),
          ),
        ),
        AnimatedCrossFade(
          firstChild: const SizedBox.shrink(),
          secondChild: IgnorePointer(
            ignoring: locked,
            child: Opacity(
              opacity: locked ? 0.55 : 1,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: children,
              ),
            ),
          ),
          crossFadeState:
              open ? CrossFadeState.showSecond : CrossFadeState.showFirst,
          duration: const Duration(milliseconds: 200),
        ),
        Divider(height: 1, color: VoidrauTheme.lineOf(context)),
      ],
    );
  }

  /// Greys out (and blocks input on) a section whose settings belong to the
  /// engine that is not active — e.g. the Aether hop settings while Xray
  /// is selected. The values stay visible; they just cannot be changed
  /// into a setting that would silently do nothing. IgnorePointer (not
  /// AbsorbPointer) so scroll drags still reach the ListView.
  Widget _disabledWhen(bool disabled, Widget child) => Opacity(
        opacity: disabled ? 0.4 : 1,
        child: IgnorePointer(ignoring: disabled, child: child),
      );

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: Text(t,
            style: TextStyle(
                color: VoidrauTheme.mutedOf(context), fontSize: 13)),
      );

  Widget _seg(
    String value,
    Map<String, String> items,
    ValueChanged<String> onChanged, {
    bool wrap = false,
    bool enabled = true,
  }) {
    final buttons = items.entries
        .map(
          (e) => ChoiceChip(
            label: Text(e.value, style: const TextStyle(fontSize: 12)),
            selected: value == e.key,
            onSelected: enabled ? (_) => onChanged(e.key) : null,
          ),
        )
        .toList();
    if (wrap) {
      return Wrap(spacing: 8, runSpacing: 8, children: buttons);
    }
    return Wrap(spacing: 8, children: buttons);
  }

  Widget _dropdown(
    String value,
    Map<String, String> items,
    ValueChanged<String> onChanged,
  ) {
    return DropdownButtonFormField<String>(
      // `value:` is deprecated since Flutter 3.33 and fails `flutter analyze`
      // on 3.35.7: `initialValue:` + a value key keeps the field in sync
      // when the parent state changes the selection from elsewhere.
      key: ValueKey(value),
      initialValue: items.containsKey(value) ? value : items.keys.first,
      items: items.entries
          .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
          .toList(),
      onChanged: (v) {
        if (v != null) onChanged(v);
      },
      decoration: InputDecoration(
        filled: true,
        fillColor: VoidrauTheme.surfaceOf(context),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }
}

/// A text settings field with its own controller, synced to the stored
/// [value] whenever it changes elsewhere (reset replaces the whole
/// settings object) while the field is not being edited. The old
/// `initialValue:` fields kept showing the pre-reset text.
class _SyncedTextField extends StatefulWidget {
  const _SyncedTextField({
    required this.value,
    required this.onChanged,
    required this.onSubmitted,
    this.hintText,
    this.helperText,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmitted;
  final String? hintText;
  final String? helperText;

  @override
  State<_SyncedTextField> createState() => _SyncedTextFieldState();
}

class _SyncedTextFieldState extends State<_SyncedTextField> {
  late final TextEditingController _controller;
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
  }

  @override
  void didUpdateWidget(_SyncedTextField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _controller.text != widget.value) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: _controller,
      focusNode: _focus,
      onChanged: widget.onChanged,
      onFieldSubmitted: (_) => widget.onSubmitted(),
      decoration: InputDecoration(
        hintText: widget.hintText,
        helperText: widget.helperText,
        filled: true,
        fillColor: VoidrauTheme.surfaceOf(context),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }
}

/// A numeric settings field with its own controller, synced to the stored
/// [value] whenever it changes elsewhere (reset, another page) while the
/// field is not being edited.
///
/// Typing never stores a clamped guess: an in-range value is stored (and
/// debounce-persisted by the caller) as soon as it parses, an out-of-range
/// or empty value stores nothing and is flagged with error text on blur /
/// submit. The old per-keystroke clamp stored e.g. 1024 while the field
/// still showed "2".
class _SyncedNumberField extends StatefulWidget {
  const _SyncedNumberField({
    required this.value,
    required this.min,
    required this.max,
    required this.isFa,
    required this.onChanged,
    required this.onPersistSoon,
    required this.onPersistNow,
    this.enabled = true,
    this.helperText,
  });

  final int value;
  final int min;
  final int max;
  final bool isFa;
  final bool enabled;
  final String? helperText;
  final ValueChanged<int> onChanged;
  final VoidCallback onPersistSoon;
  final VoidCallback onPersistNow;

  @override
  State<_SyncedNumberField> createState() => _SyncedNumberFieldState();
}

class _SyncedNumberFieldState extends State<_SyncedNumberField> {
  late final TextEditingController _controller;
  final FocusNode _focus = FocusNode();
  bool _showError = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.value}');
    _focus.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(_SyncedNumberField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _controller.text != '${widget.value}') {
      _controller.text = '${widget.value}';
      _showError = false;
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  int? get _parsed => int.tryParse(_controller.text.trim());

  bool get _valid {
    final n = _parsed;
    return n != null && n >= widget.min && n <= widget.max;
  }

  void _onFocusChange() {
    if (_focus.hasFocus) return;
    if (_valid) {
      widget.onChanged(_parsed!);
      widget.onPersistSoon();
      if (_showError) setState(() => _showError = false);
    } else if (!_showError) {
      setState(() => _showError = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: _controller,
      focusNode: _focus,
      enabled: widget.enabled,
      keyboardType: TextInputType.number,
      // Numbers are LTR even in the Persian UI.
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(
        helperText: widget.helperText,
        helperMaxLines: 3,
        errorText: _showError
            ? S(widget.isFa ? 'fa' : 'en')
                .numberRangeError(widget.min, widget.max)
            : null,
        filled: true,
        fillColor: VoidrauTheme.surfaceOf(context),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onChanged: (v) {
        final n = int.tryParse(v.trim());
        if (n != null && n >= widget.min && n <= widget.max) {
          widget.onChanged(n);
          widget.onPersistSoon();
          if (_showError) setState(() => _showError = false);
        }
      },
      onFieldSubmitted: (_) {
        if (_valid) {
          widget.onChanged(_parsed!);
          widget.onPersistNow();
          if (_showError) setState(() => _showError = false);
        } else {
          setState(() => _showError = true);
        }
      },
    );
  }
}
