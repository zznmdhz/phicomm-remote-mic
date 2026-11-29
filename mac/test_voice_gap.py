import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {'N1_DATA_DIR':tmp, 'N1_LOG_DIR':tmp}):
    import remote_mic_mac as mic

# One hold with a 0.65-s packet gap and repeat still arriving, then a real
# release with only a stale trailing notification. Next press is independent.
seq = iter([(10.00,10.00,9.99,True), (10.55,10.00,10.52,False),
            (10.65,10.65,10.63,True), (10.80,10.65,0.00,False),
            (11.20,10.65,0.00,False), (11.30,10.65,0.00,True),
            (12.00,12.00,11.99,True), (13.30,12.00,13.25,False)])
clock = [0.0]
last_repeat = [0.0]
posted = []
class Event:
    def wait(self, timeout):
        try: clock[0], audio.last_packet, last_repeat[0], got = next(seq)
        except StopIteration: raise AssertionError('expected loop stop')
        mic._last_f5_repeat = last_repeat[0]
        if clock[0]==13.3: stop.closed=True
        return got
    def clear(self): pass
stop = SimpleNamespace(closed=False)
stop.is_set = lambda: stop.closed
audio = SimpleNamespace(speech_event=Event(),last_packet=0,last_voice=0)
remote = SimpleNamespace(audio=audio,linkage_stop=stop,linkage_gen=1,hotkey=60)
with patch.object(mic.time,'monotonic',side_effect=lambda:clock[0]), patch.object(mic,'log'), \
     patch.object(mic,'press_hotkey',side_effect=lambda *_a,**_k:posted.append(('down',clock[0])) or True), \
     patch.object(mic,'release_hotkey',side_effect=lambda *_a,**_k:posted.append(('up',clock[0])) or True):
    mic.RemoteMic._linkage_loop(remote,1)
assert posted == [('down',10.00),('up',11.20),('down',12.00),('up',13.30)], posted
print('PASS short gap, no stale re-arm, normal release and bounded long gap')
