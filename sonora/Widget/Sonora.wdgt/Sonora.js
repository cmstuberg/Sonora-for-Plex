/* Sonora widget: what Sonora is playing, and its three buttons.
 *
 * Sonora writes ~/Library/Application Support/Sonora/Widget/state.js when the track or
 * its state changes (position + the time it was written: the bar moves on its own in
 * between) and the cover beside it. The buttons run the bundled sonora-control, which
 * hands the command to Sonora (a distributed notification). Reads once a second while
 * Dashboard is showing; nothing at all while it's hidden. */

var dir = null, state = null, lastText = null, timer = null, shownArt = null;

function load()
{
    if (window.widget) {
        var home = widget.system("/bin/echo $HOME", null).outputString.replace(/\s+$/, "");
        dir = home + "/Library/Application Support/Sonora/Widget/";
        widget.onshow = start;
        widget.onhide = stop;
    }
    drawButtons(false);
    start();
}

function start()
{
    poll();
    if (!timer)
        timer = setInterval(poll, 1000);
}

function stop()
{
    if (timer)
        clearInterval(timer);
    timer = null;
}

function poll()
{
    var x, t = null;
    if (dir) {
        try {
            x = new XMLHttpRequest();
            x.open("GET", "file://" + encodeURI(dir + "state.js"), false);
            x.send(null);
            t = x.responseText;
        } catch (e) {
            t = null;
        }
    }
    if (t != lastText) {
        lastText = t;
        try {
            state = t ? eval("(" + t + ")") : null;
        } catch (e) {
            state = null;
        }
        render();
    }
    tick();
}

function set(id, text)
{
    var e = document.getElementById(id);
    if (e.innerText != text)
        e.innerText = text;
}

function render()
{
    var on = state && state.state != "stopped" && state.title;
    var art = on && state.art ? "file://" + encodeURI(dir + state.art) : "Icon.png";
    set("title", on ? state.title : "Sonora");
    set("artist", on ? state.artist : "Nothing playing");
    set("album", on ? state.album : "");
    if (art != shownArt) {
        document.getElementById("art").src = art;
        shownArt = art;
    }
    drawButtons(on && state.state == "playing");
}

function mmss(s)
{
    s = Math.max(0, Math.floor(s));
    return Math.floor(s / 60) + ":" + (s % 60 < 10 ? "0" : "") + s % 60;
}

/* the bar and the times, moved along from when Sonora last wrote */
function tick()
{
    var on = state && state.state != "stopped" && state.duration > 0, pos = 0;
    if (on) {
        pos = state.position;
        if (state.state == "playing")
            pos += new Date().getTime() / 1000 - state.at;
        pos = Math.min(pos, state.duration);
    }
    document.getElementById("fill").style.width = on ? Math.round(212 * pos / state.duration) + "px" : "0";
    set("elapsed", on ? mmss(pos) + " / " : "");
    set("total", on ? mmss(state.duration) : "");
}

function send(what)
{
    if (!window.widget)
        return;
    if (what == "show") {
        widget.openApplication("io.github.cmstuberg.Sonora");
        return;
    }
    widget.system("./sonora-control " + what, function () { setTimeout(poll, 300); });
}

/* |<  play or pause  >|  in white */
function drawButtons(playing)
{
    var c, g, i;
    for (i = 0; i < 3; i++) {
        c = document.getElementById(["prev", "play", "next"][i]);
        g = c.getContext("2d");
        g.clearRect(0, 0, c.width, c.height);
        g.fillStyle = "rgba(255, 255, 255, 0.92)";
        if (i == 1) {
            g.beginPath();
            g.arc(17, 17, 16, 0, Math.PI * 2, false);
            g.fillStyle = "rgba(255, 255, 255, 0.18)";
            g.fill();
            g.fillStyle = "white";
            if (playing) {
                g.fillRect(11, 10, 4, 14);
                g.fillRect(19, 10, 4, 14);
            } else {
                g.beginPath();
                g.moveTo(13, 9);
                g.lineTo(13, 25);
                g.lineTo(26, 17);
                g.closePath();
                g.fill();
            }
        } else {
            g.save();
            if (i == 0) {
                g.translate(26, 0);
                g.scale(-1, 1);
            }
            g.beginPath();
            g.moveTo(6, 6);
            g.lineTo(6, 20);
            g.lineTo(17, 13);
            g.closePath();
            g.fill();
            g.fillRect(17, 6, 3, 14);
            g.restore();
        }
    }
}
