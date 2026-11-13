import std/[unittest, tables, sequtils]
import ../src/reliable
import ../src/p2p
import sim_socket

suite "reliable command stream":
  test "retries until acknowledged":
    var sender = initSender(100)
    let sent = sender.enqueue(@[1'u8, 2])
    check sent.sequence == 1
    check sender.tick(99).len == 0
    let retry = sender.tick(1)
    check retry.len == 1
    check retry[0].sequence == sent.sequence
    check retry[0].payload == sent.payload
    check retry[0].ageMs == 100
    check sender.acknowledge(AckFrame(sequence: 1))
    check sender.tick(1000).len == 0

  test "queued command age survives retransmission":
    var sender = initSender(100)
    discard sender.enqueue(@[1'u8])
    let delayed = sender.tick(600)
    check delayed.len == 1
    check delayed[0].ageMs == 600

  test "receiver buffers reordering and suppresses duplicates":
    var receiver = Receiver(next: 1, buffered: initTable[uint64, CommandFrame]())
    let second = receiver.receive(CommandFrame(sequence: 2, payload: @[2'u8]))
    check second.delivered.len == 0
    let first = receiver.receive(CommandFrame(sequence: 1, payload: @[1'u8]))
    check first.delivered.mapIt(it.payload) == @[@[1'u8], @[2'u8]]
    check receiver.receive(CommandFrame(sequence: 1, payload: @[9'u8])).delivered.len == 0

  test "lossy reordered endpoint exchange eventually delivers once":
    var sender = initSender(25)
    var receiver = Receiver(next: 1, buffered: initTable[uint64, CommandFrame]())
    var gateway = initGateway(18, 16, 0.35, 901)
    var delivered: seq[seq[byte]]
    var deliveredSequences: seq[uint64]
    var sawOutOfOrder = false
    discard sender.enqueue(@[4'u8])
    discard sender.enqueue(@[7'u8])
    for t in 0..<400:
      gateway.advance(10)
      for frame in sender.tick(10):
        gateway.send(2, Event(event: data, source: PeerInfo(id: 1),
          kind: 65535, datum: Datum(key: frame.sequence, bytes: frame.payload)))
      for e in gateway.recv(2):
        if e.datum.key > receiver.next: sawOutOfOrder = true
        let got = receiver.receive(CommandFrame(sequence: e.datum.key, payload: e.datum.bytes,
                                                ageMs: e.datum.age))
        for frame in got.delivered:
          delivered.add frame.payload
          deliveredSequences.add frame.sequence
        if got.ack.sequence != 0:
          gateway.send(1, Event(event: data, source: PeerInfo(id: 2),
            kind: 65535, datum: Datum(key: got.ack.sequence, bytes: @[1'u8])))
      for e in gateway.recv(1):
        discard sender.acknowledge(AckFrame(sequence: e.datum.key))
      if sender.pending.len == 0: break
    check delivered == @[@[4'u8], @[7'u8]]
    check deliveredSequences == @[1'u64, 2'u64]
    check sawOutOfOrder
    check gateway.dropped > 0
    check sender.pending.len == 0

  test "missing frame unblocks a full reorder buffer":
    var receiver = Receiver(next: 1)
    for i in 2..MaxBuffered+1:
      let result = receiver.receive(CommandFrame(sequence: uint64(i), payload: @[1'u8]))
      check result.ack.sequence == uint64(i)
    let result = receiver.receive(CommandFrame(sequence: 1, payload: @[1'u8]))
    check result.delivered.len == MaxBuffered+1
    check receiver.next == uint64(MaxBuffered+2)
