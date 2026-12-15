import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:zmodem_lbp/zmodem.dart';
import 'package:zmodem_lbp/src/consts.dart' as consts;
import 'package:zmodem_lbp/src/zmodem_frame.dart';

void main() {
  group('ZModemCore', () {
    test('can act as both client and server', () {
      final server = ZModemCore();
      final client = ZModemCore();

      server.initiateSend();
      client.receive(server.dataToSend()).drain();
      expect(server.receive(client.dataToSend()), [isA<ZReadyToSendEvent>()]);

      server.offerFile(ZModemFileInfo(pathname: 'foo', length: 123));
      final events = client.receive(server.dataToSend()).toList();
      expect(events, [isA<ZFileOfferedEvent>()]);

      final fileInfo = (events.single as ZFileOfferedEvent).fileInfo;
      expect(fileInfo.pathname, 'foo');
      expect(fileInfo.length, 123);

      client.acceptFile();
      expect(server.receive(client.dataToSend()), [isA<ZFileAcceptedEvent>()]);

      server.sendFileData(Uint8List.fromList([1, 2, 3]));
      expect(client.receive(server.dataToSend()), [isA<ZFileDataEvent>()]);

      server.finishSending(3);
      expect(client.receive(server.dataToSend()), [
        isA<ZFileDataEvent>(), // ZCRCE
        isA<ZFileEndEvent>(), // ZEOF
      ]);

      expect(server.receive(client.dataToSend()), [isA<ZReadyToSendEvent>()]);

      server.finishSession();
      expect(
        client.receive(server.dataToSend()),
        [isA<ZSessionFinishedEvent>()],
      );
    });

    test('cancel sequence resets session', () {
      final core = ZModemCore();
      final cancel = Uint8List.fromList([
        consts.CAN,
        consts.CAN,
        consts.CAN,
        consts.CAN,
        consts.CAN,
      ]);
      final events = core.receive(cancel).toList();
      expect(events, [isA<ZSessionCancelledEvent>()]);
      expect(core.isFinished, isFalse);
      expect(core.hasDataToSend, isFalse);
    });

    // Regression: ZFIN used to be swallowed by the state-specific wildcard
    // cases, so a session could not be ended after a file offer or while
    // receiving content. ZFIN is now handled up front in _handleFrame, before
    // the switch.
    //
    // Note: a data-introducing header (ZFILE/ZSINIT/ZDATA) leaves the parser
    // in the expectData state, so a data subpacket with a ZCRCW/ZCRCE
    // terminator must complete first to return the parser to expectHeader
    // before a ZFIN header can be parsed. (The sInit state is unreachable
    // with the parser in expectHeader — any completing data subpacket moves
    // the core to rInit — so only the two reachable states are tested.)
    test('ZFIN ends the session from receivedFileProposal', () {
      final core = ZModemCore();
      core.receive(ZModemHeader.rqinit().encode()).drain(); // init -> rInit
      // ZFILE header + file-info subpacket (ZCRCW) -> receivedFileProposal,
      // parser back to expectHeader.
      core
          .receive(
            Uint8List.fromList([
              ...ZModemHeader.file().encode(),
              ...ZModemDataPacket.fileInfo(
                ZModemFileInfo(pathname: 'x', length: 1),
              ).encode(),
            ]),
          )
          .drain();

      final events = core.receive(ZModemHeader.fin().encode()).toList();
      expect(events, [isA<ZSessionFinishedEvent>()]);
      expect(core.isFinished, isTrue);
    });

    test('ZFIN ends the session from receivingContent', () {
      final core = ZModemCore();
      core.receive(ZModemHeader.rqinit().encode()).drain(); // init -> rInit
      core
          .receive(
            Uint8List.fromList([
              ...ZModemHeader.file().encode(),
              ...ZModemDataPacket.fileInfo(
                ZModemFileInfo(pathname: 'x', length: 3),
              ).encode(),
            ]),
          )
          .drain(); // -> receivedFileProposal
      core.acceptFile(); // -> waitingContent
      // ZDATA header + data subpacket (ZCRCE) -> receivingContent, parser
      // back to expectHeader.
      core
          .receive(
            Uint8List.fromList([
              ...ZModemHeader.data(0).encode(),
              ...ZModemDataPacket.fileData(
                Uint8List.fromList([1, 2, 3]),
                eof: true,
              ).encode(),
            ]),
          )
          .drain();

      final events = core.receive(ZModemHeader.fin().encode()).toList();
      expect(events, [isA<ZSessionFinishedEvent>()]);
      expect(core.isFinished, isTrue);
    });
  });
}

extension on Iterable {
  void drain() {
    for (final _ in this) {}
  }
}
