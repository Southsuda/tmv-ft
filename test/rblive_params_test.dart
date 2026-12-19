import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_proxy.dart';

/// Shape of the live `/api/common/params` document (2026-11-05), trimmed to
/// the blocks the P2P path reads.
Map<String, dynamic> fixture() => {
  'common:p2p:v3': jsonEncode({
    'version': '3.0.3',
    'rules': [
      {
        'conditions': [
          {
            'appTypes': ['app'],
          },
        ],
        'provider': 'swarmcloud-app',
      },
      {'provider': 'swarmcloud-web'},
    ],
    'providers': {
      'swarmcloud-web': {
        'token': 'wMbDNH14R',
        'announces': {
          'WebTracker': ['https://vip1.openaocommunities.cfd/v1'],
        },
        'signals': {
          'SG': ['wss://sg1.openaocommunities.cfd'],
        },
      },
      'swarmcloud-app': {
        'token': 'wMbDNH14R',
        'announces': {
          'AppTracker': [
            'https://vip1.openaocommunities.top/v1',
            'https://vip1.openaocommunities.sbs/v1',
          ],
        },
        'signals': {
          'SG': [
            'wss://sg1.openaocommunities.top',
            'wss://sg1.openaocommunities.sbs',
            'wss://sg.meshify.cloud',
          ],
          'HK': ['wss://signal.swarmcloud.org', 'wss://signal.meshify.cloud'],
        },
      },
    },
    'basicConfig': {
      'sharePlaylist': true,
      'rbHeaders': {
        'referer': 'https://teagan01bp.mvksstick9uq6cprotection.cfd/',
        'origin': 'https://teagan01bp.mvksstick9uq6cprotection.cfd',
      },
    },
  }),
  'common:web:client': jsonEncode({
    'snd': {},
    'trd': {
      'iframePlayerDomains': [
        'jack01eo.m8ow6pride8nly2qearly.cfd',
        'jack03eo.m8ow6pride8nly2qearly.cfd',
        'tim01bp.2wc4tool8utphnumber.cfd',
        'morgan01cf.8l3duspoken587uclock.cfd',
      ],
    },
  }),
};

void main() {
  test('reads rbHeaders, iframe domains and the app provider endpoints', () {
    final p = RbLiveParams.fromParamsJson(fixture());
    expect(
      p.rbHeaders['referer'],
      'https://teagan01bp.mvksstick9uq6cprotection.cfd/',
    );
    expect(
      p.rbHeaders['origin'],
      'https://teagan01bp.mvksstick9uq6cprotection.cfd',
    );
    expect(p.iframePlayerDomains, [
      'jack01eo.m8ow6pride8nly2qearly.cfd',
      'jack03eo.m8ow6pride8nly2qearly.cfd',
      'tim01bp.2wc4tool8utphnumber.cfd',
      'morgan01cf.8l3duspoken587uclock.cfd',
    ]);
    expect(p.p2pToken, 'wMbDNH14R');
    // AppTracker (app provider), not WebTracker.
    expect(p.p2pAnnounces, [
      'https://vip1.openaocommunities.top/v1',
      'https://vip1.openaocommunities.sbs/v1',
    ]);
    // AS mapping: main = SG list, backup = HK list.
    expect(p.p2pSignalMain, [
      'wss://sg1.openaocommunities.top',
      'wss://sg1.openaocommunities.sbs',
      'wss://sg.meshify.cloud',
    ]);
    expect(p.p2pSignalBackup, [
      'wss://signal.swarmcloud.org',
      'wss://signal.meshify.cloud',
    ]);
  });

  test('degrades to empty fields on a missing/malformed document', () {
    final empty = RbLiveParams.fromParamsJson({});
    expect(empty.rbHeaders, isEmpty);
    expect(empty.iframePlayerDomains, isEmpty);
    expect(empty.p2pToken, isNull);
    expect(empty.p2pAnnounces, isEmpty);

    final bad = RbLiveParams.fromParamsJson({
      'common:p2p:v3': 'not json',
      'common:web:client': 'also not json',
    });
    // fromParamsJson must not throw on garbage; the caller falls back to
    // its compiled-in defaults.
    expect(bad.rbHeaders, isEmpty);
  });
}
