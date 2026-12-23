import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show StatsReport;
import 'package:frigate_mobile/live.dart' show sdpHasAudio, videoFrames;

void main() {
  const head = 'v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\n';
  // ignore: unnecessary_brace_in_string_interps
  const video = 'm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=rtpmap:96 H264/90000\r\na=sendonly\r\n';

  test('audio Opus accepté', () {
    expect(
      sdpHasAudio('$head${video}m=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=rtpmap:111 opus/48000/2\r\na=sendonly\r\n'),
      isTrue,
    );
  });

  test('caméra en AAC : go2rtc rejette l\'audio (port 0 ou inactive)', () {
    expect(sdpHasAudio('$head${video}m=audio 0 UDP/TLS/RTP/SAVPF 0\r\na=inactive\r\n'), isFalse);
    expect(sdpHasAudio('$head${video}m=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=inactive\r\n'), isFalse);
  });

  test('pas de ligne audio du tout', () {
    expect(sdpHasAudio('$head$video'), isFalse);
  });

  test('images décodées : seul le flux vidéo entrant compte', () {
    StatsReport r(String type, Map<String, Object> v) => StatsReport('x', type, 0, v);
    expect(
      videoFrames([
        r('inbound-rtp', {'kind': 'audio', 'framesDecoded': 5}),
        r('transport', {'framesDecoded': 9}),
        r('inbound-rtp', {'kind': 'video', 'framesDecoded': '1200'}),
      ]),
      1200,
    );
    expect(
      videoFrames([
        r('inbound-rtp', {'kind': 'audio', 'framesDecoded': 5}),
      ]),
      isNull,
    );
  });
}
