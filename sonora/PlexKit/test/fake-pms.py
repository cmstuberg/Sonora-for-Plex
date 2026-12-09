#!/usr/bin/env python2.7
"""A fake Plex Media Server for PlexKit's tests (Python 2.7, no dependencies).

  fake-pms.py PORTFILE

Listens on 127.0.0.1 on a free port and writes the port to PORTFILE. All data is made
up. Checks what a real server needs from a client: the X-Plex-* identity headers on
every request and the token (header only) on everything but /identity.

  GET  /identity                         no token needed
  GET  /library/sections                 answers 503 + Retry-After once (server starting)
  GET  /library/sections/5/all?type=8|9  250 artists / albums, paged with X-Plex-Container-*
  GET  /library/metadata/<id>/children   album 900 -> tracks 1001..1003
  GET  /library/metadata/1001            a track with Media/Part/Stream and loudness fields
  GET  /playlists?playlistType=audio
  GET  /hubs/search?query=...
  POST /playQueues  GET/PUT /playQueues/77  DELETE /playQueues/77/items/<id>
  GET /:/timeline  PUT /:/scrobble  PUT /:/rate  DELETE /playQueues/77/items

Control (no auth): GET /_ctl/log (JSON list of path, method, query), POST /_ctl/quit
"""
import BaseHTTPServer, SocketServer, json, sys, urlparse

PORTFILE = sys.argv[1]
TOKEN = 'test-token'
MACHINE = 'f00dfeedf00dfeedf00dfeedf00dfeedf00dfeed'
log = []
state = {'started': False}

def track(i, album=900):
    return {
        'ratingKey': str(i), 'key': '/library/metadata/%d' % i, 'type': 'track',
        'title': 'Test Track %d' % (i - 1000), 'parentTitle': 'Test Album',
        'grandparentTitle': 'Example Artist', 'parentRatingKey': str(album),
        'index': i - 1000, 'parentIndex': 1, 'duration': 4085, 'thumb': '/library/metadata/900/thumb/1',
        'Media': [{'id': i, 'audioCodec': 'flac', 'container': 'flac', 'duration': 4085,
                   'Part': [{'id': 5000 + i, 'key': '/library/parts/%d/1700000000/file.flac' % (5000 + i),
                             'container': 'flac', 'size': 52448,
                             'Stream': [{'id': 9000 + i, 'streamType': 2, 'codec': 'flac',
                                         'samplingRate': 44100, 'bitDepth': 16, 'channels': 2,
                                         'gain': -6.5, 'albumGain': -7.25, 'peak': 0.98, 'albumPeak': 1.0}]}]}],
    }

def artists():
    return [{'ratingKey': str(100 + i), 'key': '/library/metadata/%d/children' % (100 + i),
             'type': 'artist', 'title': 'Example Artist %03d' % i} for i in range(250)]

def albums():
    return [{'ratingKey': str(2000 + i), 'key': '/library/metadata/%d/children' % (2000 + i),
             'type': 'album', 'title': 'Test Album %03d' % i, 'parentTitle': 'Example Artist'} for i in range(250)]

def queue(n):
    items = [dict(track(1001 + k), playQueueItemID=k + 1) for k in range(n)]
    return {'MediaContainer': {'playQueueID': 77, 'playQueueSelectedItemID': 1,
                               'playQueueTotalCount': n, 'size': n, 'Metadata': items}}

class H(BaseHTTPServer.BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def reply(self, code, obj=None, headers=None):
        body = json.dumps(obj) if obj is not None else ''
        self.send_response(code)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def handle_any(self, method):
        u = urlparse.urlparse(self.path)
        q = dict(urlparse.parse_qsl(u.query))
        p = u.path
        if p == '/_ctl/log':
            return self.reply(200, log)
        if p == '/_ctl/quit':
            self.reply(200, {})
            raise SystemExit
        log.append({'method': method, 'path': p, 'query': q,
                    'start': self.headers.get('X-Plex-Container-Start'),
                    'size': self.headers.get('X-Plex-Container-Size')})
        for h in ('X-Plex-Client-Identifier', 'X-Plex-Product', 'X-Plex-Version'):
            if not self.headers.get(h):
                return self.reply(400, {'error': 'missing ' + h})
        if 'X-Plex-Token' in q:
            return self.reply(400, {'error': 'token in URL'})
        if p == '/identity':
            return self.reply(200, {'MediaContainer': {'size': 0, 'claimed': True,
                                                       'machineIdentifier': MACHINE, 'version': '1.43.5.0-test'}})
        if self.headers.get('X-Plex-Token') != TOKEN:
            return self.reply(401, {'error': 'unauthorized'})
        if p == '/library/sections':
            if not state['started']:
                state['started'] = True
                return self.reply(503, {'error': 'starting'}, {'Retry-After': '1'})
            return self.reply(200, {'MediaContainer': {'size': 2, 'Directory': [
                {'key': '5', 'type': 'artist', 'title': 'Music'},
                {'key': '1', 'type': 'movie', 'title': 'Movies'}]}})
        if p == '/library/sections/5/all':
            items = artists() if q.get('type') == '8' else albums()
            start = int(self.headers.get('X-Plex-Container-Start') or 0)
            size = int(self.headers.get('X-Plex-Container-Size') or len(items))
            page = items[start:start + size]
            return self.reply(200, {'MediaContainer': {'size': len(page), 'totalSize': len(items),
                                                       'offset': start, 'Metadata': page}},
                              {'X-Plex-Container-Start': str(start), 'X-Plex-Container-Total-Size': str(len(items))})
        if p == '/library/metadata/900/children':
            return self.reply(200, {'MediaContainer': {'size': 3, 'Metadata': [track(1001), track(1002), track(1003)]}})
        if p == '/library/metadata/1001':
            return self.reply(200, {'MediaContainer': {'size': 1, 'Metadata': [track(1001)]}})
        if p == '/playlists':
            return self.reply(200, {'MediaContainer': {'size': 1, 'Metadata': [
                {'ratingKey': '60', 'key': '/playlists/60/items', 'type': 'playlist',
                 'title': 'Test Playlist', 'playlistType': 'audio', 'smart': False, 'leafCount': 3}]}})
        if p == '/hubs/search':
            return self.reply(200, {'MediaContainer': {'size': 2, 'Hub': [
                {'type': 'artist', 'hubIdentifier': 'artist', 'size': 1, 'Metadata': artists()[:1]},
                {'type': 'track', 'hubIdentifier': 'track', 'size': 1, 'Metadata': [track(1001)]}]}})
        if p == '/playQueues' and method == 'POST':
            if q.get('includeLoudnessRamps') != '1':
                return self.reply(400, {'error': 'want includeLoudnessRamps'})
            if not q.get('uri', '').startswith('server://%s/com.plexapp.plugins.library/library/metadata/' % MACHINE):
                return self.reply(400, {'error': 'bad uri'})
            return self.reply(200, queue(3))
        if p == '/playQueues/77':
            return self.reply(200, queue(4 if method == 'PUT' else 3))
        if p.startswith('/playQueues/77/items/') and method == 'DELETE':
            return self.reply(200, queue(2))
        if p == '/:/timeline' and method == 'GET':
            for k in ('ratingKey', 'key', 'state', 'time', 'duration', 'playQueueID', 'playQueueVersion'):
                if k not in q:
                    return self.reply(400, {'error': 'missing ' + k})
            return self.reply(200)
        if p == '/:/scrobble' and method == 'PUT':
            return self.reply(200)
        if p == '/:/rate' and method == 'PUT':
            if q.get('identifier') != 'com.plexapp.plugins.library' or int(q.get('rating', 99)) not in range(-1, 11):
                return self.reply(400, {'error': 'bad rating'})
            return self.reply(200)
        if p == '/playQueues/77/items' and method == 'DELETE':
            return self.reply(200, queue(0))
        return self.reply(404, {'error': 'not found'})

    def do_GET(self): self.handle_any('GET')
    def do_POST(self): self.handle_any('POST')
    def do_PUT(self): self.handle_any('PUT')
    def do_DELETE(self): self.handle_any('DELETE')

class S(SocketServer.ThreadingMixIn, BaseHTTPServer.HTTPServer):
    daemon_threads = True

srv = S(('127.0.0.1', 0), H)
open(PORTFILE, 'w').write(str(srv.server_address[1]))
try:
    srv.serve_forever()
except SystemExit:
    pass
