import std/[monotimes, os, tables, math, strutils, sets]
import p2p, sync, trustdb, trustsync
import reliable
import client
when defined(simSockets):
  import ../tests/socket_gateway
  from std/nativesockets import Port

type
  ActionBacklog = object
    movement: Action
    hasMovement: bool
    fireCount: int

  Ship = object
    id     : Uid
    kin    : sync_k2
    trigger: sync_b
    hp     : int32
    cd     : int32
    msl    : int32
    chr    : Grapheme
    fac    : rgb

const
  usec =         1'i64
  msec =      1000'i64
  sec  = 1_000_000'i64
  tdt  = 25*msec

  kindShip    = 1'u16
  kindWitness = 2'u16
  kindCommand = high(uint16)
  etypShip  = 0b0001'u64
  shipMax   = 0xffffe

var
  t0, now, tick: int64
  randS       : int64
  ccmuMask    : uint64
  dbgDur      : int64
  dbgp        = "init"

  ships       : array[shipMax, Ship]
  shipsEnd    : int
  localDirection: sync_v2

  localPeer    = getEnv("A_PEER_ID", "1").parseBiggestUInt.uint64
  net          = initNet(PeerInfo(id: localPeer), 1)
  replication  = initSync(net, kindShip)
  commandKind  = net.register(kindCommand, once = true)

var
  commandSenders   = initTable[PeerId, Sender]()
  commandReceivers = initTable[PeerId, Receiver]()
  commandBacklogs  = initTable[PeerId, ActionBacklog]()

template liveShips: untyped = ships.toOpenArray(0, shipsEnd - 1)

proc nowUs(): int64 = getMonoTime().ticks div 1000 - t0

proc hrng(): int64 =
  let s = randS +% 17171
  var r =     s *% 0x5D747531573B1B'i64
  r= ashr(r,7) xor 0x73513D1B7117B3'i64
  randS = r
  r

proc genUid(): Uid =
  (cast[uint64](hrng()), cast[uint64](hrng()))

proc bad(s: string) =
  dbgp   = s
  dbgDur = 120

proc allocShip(): ptr Ship =
  if shipsEnd >= shipMax:
    ccmuMask = ccmuMask or etypShip
    bad("cant more entity")
    dec shipsEnd

  result = addr ships[shipsEnd]
  inc shipsEnd

proc initShips() =
  # Shared initial scenario; peer 1 owns these ships.
  for i in 0..<7:
    let ship = allocShip()
    ship[] = Ship(
      id : genUid(),
      hp : 16, cd: 0, msl: 255,
      chr: Grapheme("A"), fac: 0xeeeeee,
      kin: sync_k2(p: (float32(i*2 - 8), float32(i mod 2*3))))
    replication.owners[ships[i].id] = 1

proc shipForPeer(peer: PeerId): int =
  for i in 0..<shipsEnd:
    if replication.owners.getOrDefault(ships[i].id) == peer: return i
  -1

proc applyAction(a: Action, shipIndex = 0) =
  if shipIndex < 0 or shipIndex >= shipsEnd: return
  case a
  of actU: ships[shipIndex].kin.v = ( 0'f32,-1'f32)
  of actL: ships[shipIndex].kin.v = (-1'f32, 0'f32)
  of actR: ships[shipIndex].kin.v = ( 1'f32, 0'f32)
  of actD: ships[shipIndex].kin.v = ( 0'f32, 1'f32)
  of actBrake: ships[shipIndex].kin.v = (0'f32, 0'f32)
  of actF: ships[shipIndex].trigger.set(not ships[shipIndex].trigger.state)
  if a != actF and shipIndex == 0 and
      replication.owners.getOrDefault(ships[0].id) == localPeer:
    localDirection = ships[0].kin.v

proc recordMovement(movements: var Table[PeerId, Action], peer: PeerId,
                    command: CommandFrame) =
  if command.payload.len != 1 or command.payload[0] > byte(ord(high(Action))): return
  let action = Action(command.payload[0])
  if action != actF: movements[peer] = action

proc deferAction(backlog: var ActionBacklog, action: Action): bool =
  if action == actF:
    if backlog.fireCount >= MaxPending: return false
    inc backlog.fireCount
  else:
    backlog.movement = action
    backlog.hasMovement = true
  true

proc takeDeferred(backlog: var ActionBacklog): tuple[action: Action, available: bool] =
  if backlog.fireCount > 0:
    dec backlog.fireCount
    return (actF, true)
  if backlog.hasMovement:
    backlog.hasMovement = false
    return (backlog.movement, true)

proc sendCommand(p: Peer, frame: CommandFrame) =
  var bytes = @[0'u8]
  bytes.add frame.payload
  sendDatum(p, commandKind, Datum(key: frame.sequence, bytes: bytes, age: frame.ageMs))

proc queueAction(p: Peer, action: Action) =
  let peer = p.info.id
  if peer notin commandSenders: commandSenders[peer] = initSender()
  if peer notin commandBacklogs: commandBacklogs[peer] = ActionBacklog()
  let backlog = commandBacklogs[peer]
  if commandSenders[peer].pending.len >= MaxPending or
      backlog.hasMovement or backlog.fireCount > 0:
    if not commandBacklogs[peer].deferAction(action):
      bad("fire queue full; event not sent")
    return
  try:
    let frame = commandSenders[peer].enqueue(@[byte(ord(action))])
    sendCommand(p, frame)
  except ValueError:
    if not commandBacklogs[peer].deferAction(action):
      bad("fire queue full; event not sent")

proc act(a: Action) =
  applyAction(a, shipForPeer(localPeer))
  for p in net.all:
    queueAction(p, a)

proc serviceCommands(dt: Seconds) =
  var newestMovement = initTable[PeerId, Action]()
  for receipt in commandKind.queue:
    let peer = receipt.source
    let p = net.peers.getOrDefault(peer)
    if p.isNil or receipt.datum.bytes.len == 0: continue
    case receipt.datum.bytes[0]
    of 1'u8:
      if peer in commandSenders:
        discard commandSenders[peer].acknowledge(AckFrame(sequence: receipt.datum.key))
    of 0'u8:
      if receipt.datum.bytes.len != 2: continue
      if peer notin commandReceivers:
        commandReceivers[peer] = Receiver(next: 1, buffered: initTable[uint64, CommandFrame]())
      let accepted = commandReceivers[peer].receive(CommandFrame(
        sequence: receipt.datum.key, payload: @[receipt.datum.bytes[1]],
        ageMs: receipt.datum.age))
      if accepted.ack.sequence != 0:
        sendDatum(p, commandKind, Datum(key: accepted.ack.sequence, bytes: @[1'u8]))
      for command in accepted.delivered:
        if command.payload.len != 1 or command.payload[0] > byte(ord(high(Action))): continue
        let a = Action(command.payload[0])
        let shipIndex = shipForPeer(peer)
        if shipIndex < 0: continue
        if a != actF:
          # Delivered frames are sequence ordered; retain the latest movement
          # independently for each peer until this network batch is drained.
          newestMovement.recordMovement(peer, command)
        else:
          applyAction(a, shipIndex)
    else: discard
  commandKind.queue.setLen(0)
  for peer, action in newestMovement:
    applyAction(action, shipForPeer(peer))

  for peer, sender in commandSenders.mpairs:
    let p = net.peers.getOrDefault(peer)
    if p.isNil or p notin net.all: continue
    while sender.pending.len < MaxPending and peer in commandBacklogs:
      let deferred = commandBacklogs[peer].takeDeferred()
      if not deferred.available: break
      try:
        let frame = sender.enqueue(@[byte(ord(deferred.action))])
        sendCommand(p, frame)
      except ValueError:
        discard commandBacklogs[peer].deferAction(deferred.action)
        break
    for frame in sender.tick(uint64(max(0'i64, int64(milliseconds(dt))))):
      sendCommand(p, frame)

  var inactive: seq[PeerId]
  for peer in commandReceivers.keys:
    let p = net.peers.getOrDefault(peer)
    if p.isNil or p notin net.all: inactive.add peer
  for peer in inactive: commandReceivers.del(peer)
  inactive.setLen(0)
  for peer in commandSenders.keys:
    let p = net.peers.getOrDefault(peer)
    if p.isNil or p notin net.all: inactive.add peer
  for peer in inactive: commandSenders.del(peer)
  for peer in inactive: commandBacklogs.del(peer)

func directedVelocity(corrected, direction: sync_v2): sync_v2 =
  let speed = max(0'f32, corrected.x*direction.x + corrected.y*direction.y)
  (direction.x*speed, direction.y*speed)

proc stepShips(dt = Seconds(0.025)) =
  for i in 0..<shipsEnd:
    ships[i].kin.drift(dt)

  replication.reconcile(net, liveShips, dt)
  # Peer corrections may change speed, but cannot turn, reverse or undo braking.
  if replication.owners.getOrDefault(ships[0].id) == localPeer:
    ships[0].kin.v = directedVelocity(ships[0].kin.v, localDirection)
  replication.publish(liveShips)

  view = ships[0].kin.p
  for i in 0..<shipsEnd:
    let s = ships[i]
    draw(s.kin.p, Cell(g: s.chr, fg: s.fac, bg: colBaseBg))

proc dbDirectory(args: openArray[string]): string =
  result = "build/client/db"
  var i = 0
  while i < args.len:
    if args[i] != "--db-dir" or i + 1 >= args.len or args[i+1].len == 0:
      raise newException(ValueError, "usage: A [--db-dir DIRECTORY]")
    result = args[i+1]
    i += 2

proc main(): int =
  let dbDir = dbDirectory(commandLineParams())
  createDir(dbDir)
  let ownership = acquireLock(dbDir / ".owner.lock")
  defer: ownership.release()
  let db = new TrustDb
  db[] = trustdb.load(dbDir)
  var trustExchange = initTrustSync(net, kindWitness, db)
  trustExchange.attachPositionPolicy(net)
  if not initScreen(): return 1
  defer: db[].save(dbDir)
  defer: discard tb_shutdown()

  initShips()
  when defined(simSockets):
    ships[0].kin.v = (getEnv("A_TEST_VX", "0").parseFloat.float32, 0)
    localDirection.x = if ships[0].kin.v.x < 0: -1'f32 elif ships[0].kin.v.x > 0: 1'f32 else: 0'f32
    net.bindClient(Port(getEnv("A_GATEWAY_PORT").parseInt))
  replication.publish(liveShips)
  t0 = nowUs()
  now = 0
  var previous = -tdt
  var knownPlayers: HashSet[string]

  while true:
    let started = nowUs()
    let dt = Seconds(float64(started - previous)/float64(sec))
    previous = started

    if not gather.isNil:
      net.tick(dt)
      serviceCommands(dt)
    var discovered: seq[string]
    for p in net.all:
      if p.info.playerId.len > 0 and p.info.playerId notin knownPlayers:
        knownPlayers.incl p.info.playerId
        discovered.add p.info.playerId
    if discovered.len > 0: db[].bootstrap(discovered)
    trustExchange.step(net, float32(float64(dt)))
    screenSize()
    var mouse: i2 = v(-1,-1)
    var ev: TbEvent

    while tb_peek_event(addr ev, 0) == 0:
      if ev.kind == TB_EVENT_RESIZE:
        sdim = (ev.w, ev.h)
        continue
      if ev.kind != TB_EVENT_KEY and ev.kind != TB_EVENT_MOUSE: continue

      case uint32(ev.key)
      of keyUp   : act(actU)
      of keyLeft : act(actL)
      of keyRight: act(actR)
      of keyDown : act(actD)
      of keyClick: mouse = (ev.x, ev.y)
      of TB_KEY_CTRL_C, TB_KEY_ESC: return 0
      else: discard

    drawPad(mouse, act)
    stepShips(dt)
    when defined(simSockets):
      let statePath = getEnv("A_STATE_FILE")
      writeFile(statePath & ".tmp", $ships[0].kin.p.x & " " & $ships[0].kin.p.y)
      moveFile(statePath & ".tmp", statePath)

    if dbgDur > 0:
      debugHeader(dbgp)
      dec dbgDur

    presentScreen()

    now = nowUs()
    let remaining = tdt - (now - started)
    if remaining >= msec: sleep(int(remaining div msec))
    inc tick

when defined(aTests):
  include ../tests/game_checks
elif isMainModule:
  quit main()
