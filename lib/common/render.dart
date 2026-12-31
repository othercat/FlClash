import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter/scheduler.dart';

class Render {
  static Render? _instance;
  bool _isPaused = false;
  bool _displayPaused = false;
  bool get displayPaused => _displayPaused;
  bool _resumeOnWake = false;

  void setDisplayPaused(bool paused) {
    if (paused == _displayPaused) return;
    _displayPaused = paused;
    if (paused) {
      _resumeOnWake = !_isPaused;
      _pause();
    } else if (_resumeOnWake) {
      _resume();
    }
  }

  final _dispatcher = SchedulerBinding.instance.platformDispatcher;
  FrameCallback? _beginFrame;
  VoidCallback? _drawFrame;

  Render._internal();

  factory Render() {
    _instance ??= Render._internal();
    return _instance!;
  }

  void active() {
    resume();
    pause();
  }

  void pause() {
    if (_displayPaused) _resumeOnWake = false;
    throttler.call(
      FunctionTag.renderPause,
      _pause,
      duration: const Duration(seconds: 5),
    );
  }

  void resume() {
    throttler.cancel(FunctionTag.renderPause);
    if (_displayPaused) {
      _resumeOnWake = true;
      return;
    }
    _resume();
  }

  void _pause() async {
    if (_isPaused) return;
    _isPaused = true;
    _beginFrame = _dispatcher.onBeginFrame;
    _drawFrame = _dispatcher.onDrawFrame;
    _dispatcher.onBeginFrame = null;
    _dispatcher.onDrawFrame = null;
    commonPrint.log('pause');
  }

  void _resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _dispatcher.onBeginFrame = _beginFrame;
    _dispatcher.onDrawFrame = _drawFrame;
    _dispatcher.scheduleFrame();
    commonPrint.log('resume');
  }
}

final Render? render = system.isDesktop ? Render() : null;
