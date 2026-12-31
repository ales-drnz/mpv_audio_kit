// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

/// test/web/parity_trace.txt, for the apps that cannot read it:
/// web_parity_native_test.dart keeps the two equal.
const parityTrace = '''
milestone loaded ? 0/0 cover=none
milestone completed false
milestone start
milestone loaded long 0/1 cover=none
milestone restart playing=false
milestone restart playing=true
milestone end stop long duration=5.0 position=set
milestone start
milestone loaded first 0/2 cover=none
milestone restart playing=true
milestone end eof first duration=1.0 position=set
milestone start
milestone loaded second 1/2 cover=none
milestone restart playing=true
milestone completed true
milestone end stop second duration=1.0 position=set
milestone completed false
milestone start
milestone loaded resolved 0/1 cover=image/png
milestone restart playing=false
af format=format=floatp,@aek_equalizer_0:lavfi-equalizer=frequency=%8%1000.000:gain=%5%3.000
playing false to false
duration 5.0
duration 1.0
params 44100/Channels.mono
params 48000/Channels.stereo
params 22050/Channels.mono
''';
