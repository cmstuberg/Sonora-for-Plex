/* PKItem: one Plex metadata item (artist, album, track, playlist, library section),
 * a thin wrapper over the server's JSON so fields Plex adds later are never lost.
 * PKTrack adds what playback needs: the file to fetch and the loudness analysis. */
#import <Foundation/Foundation.h>

typedef enum {
    PKTypeUnknown = 0, PKTypeArtist = 8, PKTypeAlbum = 9, PKTypeTrack = 10, PKTypePlaylist = 15
} PKType;

@interface PKItem : NSObject {
    NSDictionary *dict;
}
+ (id)itemWithDictionary:(NSDictionary *)d;      /* a PKTrack for type "track" */
+ (NSArray *)itemsFromContainer:(NSDictionary *)mediaContainer;   /* Metadata or Directory */
- (id)initWithDictionary:(NSDictionary *)d;
- (NSDictionary *)dictionary;

- (NSString *)string:(NSString *)key;            /* nil if absent */
- (long long)integer:(NSString *)key;            /* 0 if absent */
- (double)number:(NSString *)key;

- (NSString *)ratingKey;
- (NSString *)key;                               /* e.g. /library/metadata/123/children */
- (NSString *)title;
- (NSString *)typeName;                          /* "artist", "album", "track", ... */
- (PKType)itemType;
- (NSString *)parentTitle;                       /* album of a track, artist of an album */
- (NSString *)grandparentTitle;                  /* artist of a track */
- (NSString *)thumb;                             /* image path for art requests */
- (NSString *)parentThumb;
- (int)index;                                    /* track number */
- (int)parentIndex;                              /* disc number */
- (int)year;
- (double)duration;                              /* seconds */
- (int)userRating;                               /* 0-10, 0 if unrated */
- (int)viewCount;
@end

@interface PKTrack : PKItem
- (NSDictionary *)media;                         /* first Media */
- (NSDictionary *)part;                          /* its first Part */
- (NSDictionary *)audioStream;                   /* its audio Stream, if the server sent streams */
- (NSString *)partKey;                           /* /library/parts/<id>/<changestamp>/file.flac */
- (NSString *)container;                         /* "flac", "mp3", "mp4", ... */
- (NSString *)codec;                             /* audio codec */
- (long long)partSize;                           /* bytes */
- (int)sampleRate;
- (int)bitDepth;
/* Loudness analysis, on the audio Stream when the play queue was asked for it with
 * includeLoudnessRamps=1 (checked on PMS 1.43.5; values arrive as strings).
 * hasLoudness is NO when they're missing. */
- (BOOL)hasLoudness;
- (double)gain;                                  /* dB, track mode */
- (double)albumGain;                             /* dB, album mode */
- (double)peak;                                  /* linear */
- (double)albumPeak;
/* "dB seconds;dB seconds;..." over the first (start) and last (end: seconds before the
 * end) few seconds, rising towards the track's level; nil without them. Sweet Fades. */
- (NSString *)startRamp;
- (NSString *)endRamp;
@end
