import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/remote_page.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:window_size/window_size.dart' as window_size;

/// 원격 탭을 크롬 탭처럼 끌어 옮긴다(2026-12-19 Chang: 두 매장을 나란히 띄워 비교하고
/// 싶은데 탭을 번갈아 누르기 힘들다 → 떼기, 다 보고 나면 한 창으로 → 합치기).
///
/// - 탭이 둘 이상인 창: 탭을 탭 줄 밖으로 끌어내는 순간 그 매장이 새 창으로 떨어져 나와
///   커서를 따라온다. 놓은 자리에 그대로 선다.
/// - 탭이 하나뿐인 창: 탭을 잡고 끌면 창이 통째로 커서를 따라온다.
/// - 어느 쪽이든 다른 원격 창의 탭 줄 위에서 놓으면 그 창에 합쳐진다. 그 창 탭 줄이 강조되고,
///   끌리던 창은 커서 아래로 비켜 매달려 놓을 자리를 가리지 않는다. 떼어 낸 원래 창의 탭
///   줄에 도로 놓으면 되돌아간다.
///
/// 세션은 끊지 않는다. 창 사이 이동은 우클릭 [새 창으로 분리]와 같은 길이다 — 받는 창이
/// 세션을 이어받고 보낸 창에 남은 화면 자료를 가져가며, 보낸 창은 세션을 닫지 않은 채 탭만
/// 치운다(closeSessionOnDispose=false → 지원기록·그리기 정리도 안 돈다).
///
/// 끄는 동안 커서 이벤트는 처음 누른 창이 끝까지 받는다(맥은 누른 창으로 끌기 이벤트가 가고,
/// 윈도우는 누른 창이 마우스를 붙잡는다 — 창들이 한 스레드라 다른 창이 앞에 나와도 그대로다).
/// 그래서 이 창이 전역 포인터 경로로 커서를 지켜보며 떨어져 나온 창은 메시지로 옮긴다. 끄는
/// 도중 탭이 다른 창으로 넘어가 탭 위젯이 사라지므로 끌기 상태는 탭이 아니라 이 객체가 갖는다.
///
/// 창 자리는 운영체제 커서 값으로 정한다(common.dart 탭 끌기 주석의 좌표 규칙). 창이 커서를
/// 따라 움직이는 동안에는 창 기준 좌표가 매번 달라져 기준으로 쓸 수 없다.
class CrTabDrag {
  CrTabDrag({required this.windowId, required this.tabController});

  final int Function() windowId;
  final DesktopTabController tabController;

  // 탭 줄 아래로 이만큼(논리 픽셀) 내려와야 떼기로 본다. 탭을 누르다 손이 조금 끌린
  // 것까지 떼어 버리면 안 된다.
  static const double _kDetachDistance = 40;
  // 다른 창 탭 줄 아래로 이만큼까지도 그 줄에 놓은 것으로 본다(논리 픽셀).
  static const double kDropSlack = 12;

  _Drag? _d;

  /// 탭을 잡고 끌기 시작했다([TabDragStartCallback]).
  void start(String key, int pointer, Offset anchor, double barBottom,
      Size viewSize) {
    if (!isMacOS && !isWindows) return;
    final old = _d;
    if (old != null) {
      if (old.pointer == pointer) return;
      // 앞 끌기의 손 뗌을 못 받았다. 마우스는 하나라 새로 눌렀으면 앞 끌기는 끝난 것이다 —
      // 창은 있던 자리에 두고 정리만 한다(안 그러면 이 창에서 탭 끌기가 영영 안 된다).
      crTabDragTrace('앞 끌기의 손 뗌을 못 받아 정리함');
      _finish(old, drop: false);
    }
    final page = tabController.widget(key);
    if (page is! RemotePage || !page.hasState) {
      crTabDragTrace('시작 무시: $key 의 원격 화면이 아직 없음');
      return;
    }
    final ffi = page.ffi;
    // 접속 정보를 아직 못 받은 탭(접속 중·실패)은 다른 창으로 넘길 화면 자료가 없다.
    // 우클릭 [새 창으로 분리]도 같은 조건에서만 보인다.
    final movable = ffi.ffiModel.pi.isSet.isTrue;
    final single = tabController.length < 2;
    final d = _Drag(
      key: key,
      sessionId: '${ffi.sessionId}',
      pointer: pointer,
      anchor: anchor,
      barBottom: barBottom,
      viewSize: viewSize,
      single: single,
      movable: movable,
      // 최대화된 창을 통째로 옮기면 최대화 상태가 어긋난다. 그때는 합치기만 한다.
      canSelfMove: !stateGlobal.isMaximized.value,
      // 여러 탭 창의 연결 전 탭은 뗄 수 없다. 그래도 끌어내면 왜 안 되는지는 알려 준다 —
      // 아무 반응이 없으면 고장으로 보인다(12-19 Chang: "맥미니 탭은 안 되네").
      blocked: !single && !movable,
    );
    _d = d;
    if (d.blocked) {
      crTabDragTrace('시작: $key 는 아직 연결 전이라 뗄 수 없음 — 끌어내면 안내만');
      GestureBinding.instance.pointerRouter.addGlobalRoute(_route);
      return;
    }
    crTabDragTrace('시작: $key '
        '${single ? '탭 하나 — 창째 이동' : '탭 ${tabController.length}개 — 떼기'}'
        '${movable ? '' : ' (연결 전이라 합치기 없음)'}'
        '${d.canSelfMove ? '' : ' (최대화라 창 이동 없음)'}');
    GestureBinding.instance.pointerRouter.addGlobalRoute(_route);
    d.ready = _prepare(d);
  }

  void dispose() {
    final d = _d;
    if (d != null) _finish(d, drop: false);
  }

  Future<void> _prepare(_Drag d) async {
    try {
      final info = await window_size.getWindowInfo();
      d.src = info.frame;
      d.scale = isWindows ? info.scaleFactor : 1.0;
      d.screens = await window_size.getScreenList();
      final res = await DesktopMultiWindow.invokeMethod(
          kMainWindowId, kWindowEventCrTabDropTargets, '${windowId()}');
      final targets = <_Target>[];
      if (res is String && res.isNotEmpty) {
        for (final item in jsonDecode(res) as List) {
          final t = _Target.parse(item);
          if (t != null) targets.add(t);
        }
      }
      if (!d.single) {
        // 떼어 낸 원래 창에도 도로 놓을 수 있다. 끄는 동안 다른 원격 창들보다 앞에 있다.
        final src = info.frame;
        targets.add(_Target(
          id: windowId(),
          frame: src,
          zone: Rect.fromLTRB(src.left, src.top, src.right,
              src.top + (d.barBottom + kDropSlack) * d.scale),
          keys: const [],
          activeAt: 1 << 62,
        ));
      }
      d.targets = targets;
      // 탭 하나짜리 창은 창째 끌린다 — 커서 밑 창들 가운데 이 창 자신을 빼고 봐야 한다.
      if (d.single) d.noteFrame(info.frame);
      crTabDragTrace('준비: 창 ${_rect(info.frame)} 배율 ${d.scale} '
          '화면 ${d.screens.length}개 놓을 곳 ${targets.map((t) => t.id).toList()}');
    } catch (e) {
      crTabDragTrace('준비 실패: $e');
    }
  }

  static String _rect(Rect r) => '${r.left.round()},${r.top.round()} '
      '${r.width.round()}x${r.height.round()}';

  void _route(PointerEvent e) {
    final d = _d;
    if (d == null || e.pointer != d.pointer) return;
    if (e is PointerMoveEvent) {
      d.local = e.position;
      _onMove(d);
    } else if (e is PointerUpEvent) {
      d.local = e.position;
      _finish(d, drop: true);
    } else if (e is PointerCancelEvent) {
      _finish(d, drop: false);
    }
  }

  void _onMove(_Drag d) {
    if (d.phase == _Phase.pressed) {
      if (d.blocked) {
        if (_isOut(d, d.local)) {
          showToast('연결된 매장만 다른 창으로 옮길 수 있습니다');
          _finish(d, drop: false);
        }
        return;
      }
      if (d.single) {
        d.phase = _Phase.moving;
      } else if (_isOut(d, d.local)) {
        d.phase = _Phase.detached;
        crTabDragTrace('탭 줄 밖으로 끌어냄 — 새 창으로 뗌');
        d.floating = _detach(d);
      } else {
        return;
      }
    }
    _pump(d);
  }

  bool _isOut(_Drag d, Offset p) {
    final s = d.viewSize;
    if (p.dx < 0 || p.dy < 0 || p.dx > s.width || p.dy > s.height) {
      return true;
    }
    return p.dy > d.barBottom + _kDetachDistance;
  }

  // 탭을 새 창으로 뗀다. 새 창은 처음부터 커서 자리에 뜬다. 탭을 받은 창 번호를 돌려준다.
  Future<int?> _detach(_Drag d) async {
    await d.ready;
    final src = d.src;
    final cursor = _cursor(d);
    var at = '';
    if (src != null && cursor != null) {
      final f = Rect.fromLTWH(cursor.dx - d.anchor.dx * d.scale,
          cursor.dy - d.anchor.dy * d.scale, src.width, src.height);
      at = ',${f.left},${f.top},${f.width},${f.height}';
      d.noteFrame(f);
    }
    try {
      final id = await DesktopMultiWindow.invokeMethod(
          kMainWindowId,
          kWindowEventMoveTabToNewWindow,
          '${windowId()},${d.key},${d.sessionId},RemoteDesktop$at');
      crTabDragTrace('뗌: 받은 창 $id 처음 자리 '
          '${at.isEmpty ? '없음(저장된 위치)' : at.substring(1).split(',').map((v) => double.parse(v).round()).join(',')} '
          '커서 ${crTraceXY(cursor)}');
      return id is int ? id : null;
    } catch (e) {
      crTabDragTrace('떼기 실패: $e');
      return null;
    }
  }

  // 커서 이벤트는 초당 수십 번 온다. 창 옮기기는 앞의 것이 끝난 뒤 가장 최근 자리로만
  // 한 번씩 한다(밀리면 창이 커서를 뒤늦게 쫓는다).
  void _pump(_Drag d) {
    d.dirty = true;
    if (d.pumping) return;
    d.pumping = true;
    () async {
      try {
        await d.ready;
        while (d.dirty && identical(_d, d)) {
          d.dirty = false;
          await _step(d);
        }
      } catch (e) {
        debugPrint('CrTabDrag step: $e');
      } finally {
        d.pumping = false;
      }
    }();
  }

  Future<void> _step(_Drag d) async {
    int? fid;
    if (d.phase == _Phase.detached) {
      fid = await d.floating;
      if (fid == null) return;
    }
    if (!identical(_d, d)) return;
    final os = crCursorPosition(d.screens);
    if (os == null && !d.cursorWarned) {
      d.cursorWarned = true;
      crTabDragTrace('운영체제 커서를 못 읽음 — 창 기준 좌표로 대신함');
    }
    final cursor = os ?? _fallbackCursor(d);
    if (cursor == null) return;
    final target = _hit(d, cursor);
    _setHover(d, target);
    final hang = target != null;
    if (d.phase == _Phase.moving) {
      // 커서를 못 읽으면 창은 그대로 두고 합치기만 한다.
      if (os == null || !d.canSelfMove) return;
      d.selfMoved = true;
      final f = await crMoveWindowToCursor(os, d.anchor, hang: hang);
      if (f != null) d.noteFrame(f);
    } else if (fid != null) {
      try {
        final r = await DesktopMultiWindow.invokeMethod(
            fid,
            kWindowEventCrFollow,
            jsonEncode({
              'x': cursor.dx,
              'y': cursor.dy,
              'ax': d.anchor.dx,
              'ay': d.anchor.dy,
              ..._sizeArgs(d),
              'hang': hang,
            }));
        final f = _parseFrame(r);
        if (f != null) d.noteFrame(f);
      } catch (_) {
        // 새 창이 아직 뜨는 중이면 받을 곳이 없다. 다음 움직임에 다시 보낸다.
      }
    }
  }

  Offset? _cursor(_Drag d) => crCursorPosition(d.screens) ?? _fallbackCursor(d);

  // 운영체제 커서를 못 읽을 때는 이 창 기준 좌표로 — 이 창이 제자리일 때만 맞다.
  Offset? _fallbackCursor(_Drag d) {
    final src = d.src;
    if (src == null || d.selfMoved) return null;
    return src.topLeft + d.local * d.scale;
  }

  // 떨어져 나온 창은 원래 창과 같은 크기(논리 픽셀)로 선다. 새로 만든 창은 처음 크기가
  // 제각각이고, 다시 쓰는 창은 예전 크기를 갖고 있다.
  Map<String, double> _sizeArgs(_Drag d) {
    final src = d.src;
    if (src == null) return const {};
    return {'w': src.width / d.scale, 'h': src.height / d.scale};
  }

  // 커서 밑에 탭 줄이 있는 원격 창. 그 탭 줄이 실제로 보여야 한다 — 운영체제에 커서 밑 창들의
  // 겹친 순서를 물어, 끌리는 창 자신을 빼고 맨 위가 그 창일 때만 놓을 곳이다. 홈 창이나 다른
  // 프로그램이 덮고 있으면 놓을 곳이 아니다(덮인 탭 줄에 합치면 탭이 사라진 것처럼 보인다).
  _Target? _hit(_Drag d, Offset c) {
    if (!d.movable) return null;
    final cands = [
      for (final t in d.targets)
        // 같은 매장이 이미 있는 창에는 합치지 않는다(같은 탭 이름이 둘이 된다).
        if (!t.keys.contains(d.key) && t.zone.contains(c)) t
    ];
    if (cands.isEmpty) return null;
    final stack = crWindowStackAt(c, d.screens);
    if (stack == null) {
      if (!d.stackWarned) {
        d.stackWarned = true;
        crTabDragTrace('창 겹침 순서를 못 읽음 — 마지막으로 앞에 나온 창으로 가늠함');
      }
      return _topByFocus(d, c, cands);
    }
    var skipped = false;
    for (final w in stack) {
      // 끌리는 창 자신(커서 밑에 잡은 탭이 있다). 운영체제는 움직이는 창 자리를 한두 박자
      // 늦게 알려 주므로 최근 몇 자리 가운데 하나와 맞으면 그 창이다(지금 자리 하나로만
      // 맞추면 놓을 곳 강조가 깜빡였다 — 12-19 실측). 자리가 같은 창이 둘이면 앞의 하나만 뺀다.
      if (!skipped && w.me && d.isDragFrame(w.frame)) {
        skipped = true;
        continue;
      }
      _Target? best;
      if (w.me) {
        for (final t in cands) {
          if (crSameFrame(w.frame, t.frame) &&
              (best == null || t.activeAt > best.activeAt)) {
            best = t;
          }
        }
      }
      if (best == null) {
        final who = '${w.me ? '이 앱의 다른 창' : '다른 프로그램'}'
            '${w.owner.isEmpty ? '' : ' ${w.owner}'} ${_rect(w.frame)}';
        if (d.lastBlock != who) {
          d.lastBlock = who;
          crTabDragTrace('놓을 곳 탭 줄이 가려짐: $who');
        }
      }
      return best;
    }
    return null;
  }

  // 운영체제에 겹친 순서를 못 물을 때 — 마지막으로 앞에 나온 원격 창이 맨 위라고 본다.
  _Target? _topByFocus(_Drag d, Offset c, List<_Target> cands) {
    _Target? best;
    for (final t in cands) {
      if (best == null || t.activeAt > best.activeAt) best = t;
    }
    if (best == null) return null;
    for (final t in d.targets) {
      if (t.activeAt > best.activeAt && t.frame.contains(c)) return null;
    }
    return best;
  }

  static Rect? _parseFrame(dynamic r) {
    if (r is! String || r.isEmpty) return null;
    try {
      final m = jsonDecode(r);
      if (m is! Map) return null;
      final l = m['l'], t = m['t'], rr = m['r'], b = m['b'];
      if (l is! num || t is! num || rr is! num || b is! num) return null;
      return Rect.fromLTRB(
          l.toDouble(), t.toDouble(), rr.toDouble(), b.toDouble());
    } catch (_) {
      return null;
    }
  }

  void _setHover(_Drag d, _Target? t) {
    final prev = d.hover;
    if (prev?.id == t?.id) return;
    d.hover = t;
    crTabDragTrace(t == null ? '놓을 곳 벗어남' : '놓을 곳: 창 ${t.id} 탭 줄');
    if (prev != null) _sendHover(prev.id, false);
    if (t != null) _sendHover(t.id, true);
  }

  void _sendHover(int id, bool on) {
    if (id == windowId()) {
      tabController.crDropHover.value = on;
      return;
    }
    DesktopMultiWindow.invokeMethod(id, kWindowEventCrDropHover, on ? '1' : '0')
        .catchError((e) {
      debugPrint('CrTabDrag hover: $e');
      return null;
    });
  }

  // 끌기를 마친다. [drop]: 손을 뗐다 — 놓은 자리에 세우거나 그 밑의 창에 합친다.
  // 아니면(취소·손 뗌을 놓침) 창은 지금 자리에 그대로 둔다.
  void _finish(_Drag d, {required bool drop}) {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_route);
    if (identical(_d, d)) _d = null;
    () async {
      try {
        await d.ready;
      } catch (_) {}
      // 진행 중이던 창 옮기기가 끝난 뒤에 마무리한다. 아니면 마지막 자리 맞춤 뒤에 늦게
      // 도착한 따라오기가 창을 다시 옮긴다.
      for (var i = 0; d.pumping && i < 300; i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      final cursor = drop ? _cursor(d) : null;
      // 손을 뗀 자리에 강조가 떠 있었다면 그 창에 합친다 — 사용자가 본 대로 된다.
      final shown = d.hover;
      final target = cursor == null
          ? null
          : _hit(d, cursor) ??
              (shown != null && shown.zone.contains(cursor) ? shown : null);
      crTabDragTrace('끝: ${drop ? '손 뗌' : '취소'} 단계 ${d.phase.name} '
          '커서 ${crTraceXY(cursor)} 놓을 곳 ${target?.id ?? '없음'}');
      _setHover(d, null);
      switch (d.phase) {
        case _Phase.pressed:
          // 탭 줄 안에서 놓았다 — 탭을 누른 것뿐이다.
          return;
        case _Phase.moving:
          if (target != null &&
              await _merge(d, from: windowId(), to: target.id)) {
            return;
          }
          if (cursor != null && d.selfMoved) {
            await crMoveWindowToCursor(cursor, d.anchor, fit: true);
          }
          // 연결 전 탭 하나뿐인 창을 다른 창 탭 줄에 놓았다 — 합치지 못하는 까닭을 알려 준다.
          if (!d.movable &&
              cursor != null &&
              d.targets.any((t) => t.zone.contains(cursor))) {
            showToast('연결된 매장만 다른 창에 합칠 수 있습니다');
          }
          return;
        case _Phase.detached:
          final fid = await d.floating;
          if (fid == null) return;
          // 떨어져 나온 창이 화면 자료를 다 받기 전에는 다시 옮길 수 없다(놓는 손이 아주
          // 빠를 때). 기다려도 안 되거나 합치지 못하면 놓은 자리에 둔다.
          if (target != null) {
            if (!await _waitReady(fid, d.key)) {
              crTabDragTrace('새 창 $fid 이 아직 화면 자료를 못 받아 합치지 않음');
            } else if (await _merge(d, from: fid, to: target.id)) {
              return;
            }
          }
          await _endFollow(d, fid, cursor, focus: drop);
      }
    }();
  }

  Future<bool> _waitReady(int fid, String key) async {
    for (var i = 0; i < 50; i++) {
      try {
        final ok = await DesktopMultiWindow.invokeMethod(
            fid, kWindowEventCrTabReady, key);
        if (ok == true) return true;
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 100));
    }
    return false;
  }

  // 떨어져 나온 창에 끌기가 끝났음을 알린다. 자리를 주면 커서가 있는 화면 안으로 맞춰 서고,
  // [focus] 면 앞으로 나온다. 창이 아직 뜨는 중일 수 있어 받을 때까지 잠깐 되풀이한다.
  Future<void> _endFollow(_Drag d, int fid, Offset? cursor,
      {required bool focus}) async {
    final args = jsonEncode({
      if (cursor != null) 'x': cursor.dx,
      if (cursor != null) 'y': cursor.dy,
      'ax': d.anchor.dx,
      'ay': d.anchor.dy,
      ..._sizeArgs(d),
      'focus': focus,
    });
    for (var i = 0; i < 50; i++) {
      try {
        final ok = await DesktopMultiWindow.invokeMethod(
            fid, kWindowEventCrFollowEnd, args);
        if (ok == true) return;
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 100));
    }
    crTabDragTrace('새 창 $fid 이 끌기 끝 알림을 받지 못함');
  }

  Future<bool> _merge(_Drag d, {required int from, required int to}) async {
    try {
      final ok = await DesktopMultiWindow.invokeMethod(
          kMainWindowId,
          kWindowEventCrMoveTabToWindow,
          jsonEncode({
            'from': from,
            'to': to,
            'id': d.key,
            'session_id': d.sessionId,
          }));
      crTabDragTrace('합치기 창 $from → 창 $to: ${ok == true ? '됨' : '안 됨'}');
      return ok == true;
    } catch (e) {
      crTabDragTrace('합치기 실패 창 $from → 창 $to: $e');
      return false;
    }
  }
}

enum _Phase {
  // 눌렀지만 아직 탭 줄 안이다.
  pressed,
  // 탭 하나뿐인 창을 통째로 끄는 중.
  moving,
  // 새 창으로 떼어 내 그 창을 끄는 중.
  detached,
}

class _Drag {
  _Drag({
    required this.key,
    required this.sessionId,
    required this.pointer,
    required this.anchor,
    required this.barBottom,
    required this.viewSize,
    required this.single,
    required this.movable,
    required this.canSelfMove,
    required this.blocked,
  });

  final String key;
  final String sessionId;
  final int pointer;
  final Offset anchor;
  final double barBottom;
  final Size viewSize;
  final bool single;
  final bool movable;
  final bool canSelfMove;
  final bool blocked;

  _Phase phase = _Phase.pressed;
  Offset local = Offset.zero;
  Future<void> ready = Future.value();
  Rect? src;
  double scale = 1.0;
  List<window_size.Screen> screens = const [];
  List<_Target> targets = const [];
  Future<int?>? floating;
  _Target? hover;
  bool selfMoved = false;
  bool cursorWarned = false;
  bool stackWarned = false;

  // 끌리는 창(탭 하나 창이면 자기, 떼어 냈으면 떨어져 나온 창)의 최근 자리들(마지막이 지금).
  final List<Rect> _dragFrames = [];

  void noteFrame(Rect f) {
    _dragFrames.add(f);
    if (_dragFrames.length > 8) _dragFrames.removeAt(0);
  }

  bool isDragFrame(Rect f) => _dragFrames.any((e) => crSameFrame(e, f));

  // 마지막으로 기록한 '놓을 곳이 가려짐' — 같은 내용을 움직일 때마다 남기지 않는다.
  String? lastBlock;
  bool dirty = false;
  bool pumping = false;
}

/// 끄는 탭을 놓을 수 있는 원격 창(window_size 좌표). [frame] 은 창 전체, [zone] 은 그 창
/// 탭 줄 자리, [activeAt] 은 마지막으로 앞에 나온 시각 — 겹친 순서는 운영체제에 묻고,
/// 이 값은 그걸 못 물을 때와 자리가 똑같은 창 둘을 가를 때만 쓴다.
class _Target {
  _Target({
    required this.id,
    required this.frame,
    required this.zone,
    required this.keys,
    required this.activeAt,
  });

  final int id;
  final Rect frame;
  final Rect zone;
  final List<String> keys;
  final int activeAt;

  static _Target? parse(dynamic item) {
    try {
      final m = jsonDecode('$item') as Map<String, dynamic>;
      Rect rect(String name) {
        final z = m[name] as Map<String, dynamic>;
        double v(String k) => (z[k] as num).toDouble();
        return Rect.fromLTRB(v('l'), v('t'), v('r'), v('b'));
      }

      return _Target(
        id: m['id'] as int,
        frame: rect('frame'),
        zone: rect('zone'),
        keys: (m['keys'] as List).map((e) => '$e').toList(),
        activeAt: (m['at'] as num).toInt(),
      );
    } catch (e) {
      debugPrint('CrTabDrag target: $e');
      return null;
    }
  }
}
