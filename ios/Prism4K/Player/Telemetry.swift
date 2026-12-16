import SwiftUI
import Charts

struct Dashboard: View {
    @ObservedObject var player: Playback
    private var f: Frame { player.frame }
    private var rows: [String] {
        ["视频  "+f.codec, "色彩  "+f.color, String(format:"同步  %.3f fps",f.fps),
         "音频  "+f.audio, "Metal · "+(f.hw == "no" ? "软解":f.hw), "通道  "+player.route]
    }
    var body: some View {
        VStack(spacing:6) {
            HStack {
                Text(f.rate.map { String(format:"%.1f Mbps",$0) } ?? "— Mbps").font(.system(size:20,weight:.bold,design:.monospaced))
                Spacer()
                Text("已缓冲 \(Int(f.cache)) 秒").font(Ink.mono)
            }
            Chart(player.rates.indices,id:\.self) { index in
                let x = index + 60 - player.rates.count
                AreaMark(x:.value("秒",x),y:.value("Mbps",player.rates[index]))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors:[Ink.cyan.opacity(0.6),.clear],startPoint:.top,endPoint:.bottom))
                LineMark(x:.value("秒",x),y:.value("Mbps",player.rates[index]))
                    .interpolationMethod(.monotone).foregroundStyle(Ink.cyan)
            }.chartXScale(domain:0...59).chartXAxis(.hidden).chartYAxis(.hidden).frame(height:42)
            LineProgress(fraction:f.cache/60)
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],alignment:.leading,spacing:6) {
                ForEach(rows.indices,id:\.self) { i in
                    Text(rows[i]).font(Ink.mono).lineLimit(1).minimumScaleFactor(0.66).foregroundStyle(Ink.secondary)
                }
            }
        }.padding(16).frame(maxWidth:.infinity,minHeight:184)
    }
}

struct Scrubber: View {
    @ObservedObject var player: Playback
    @State private var point = 0.0
    @State private var marker: Double?
    @State private var requested: Double?
    private var f: Frame { player.frame }
    private var duration: Double { max(1,f.duration) }
    var current: Double { player.dragging ? point:f.position }
    private var marks: [Chapter] {
        var chapters = f.chapters
        if let range = player.intro {
            chapters += [Chapter(id:range.lowerBound,name:"片头"),Chapter(id:range.upperBound,name:"正片")]
        }
        return chapters.sorted { $0.id < $1.id }
    }
    var body: some View {
        HStack(spacing:12) {
            Text(clockText(current))
            GeometryReader { geo in
                let width = max(1,geo.size.width)
                let position = min(width,max(0,width*current/duration))
                ZStack(alignment:.leading) {
                    ZStack(alignment:.leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(.white.opacity(0.28)).frame(width:min(width,width*max(0,f.position+f.cache)/duration))
                        Capsule().fill(.white).frame(width:position).shadow(color:Ink.cyan,radius:4)
                        ForEach(marks.indices,id:\.self) { i in
                            Rectangle().fill(Ink.cyan).frame(width:2).offset(x:width*marks[i].id/duration)
                        }
                    }.frame(height:player.dragging ? Tokens.thick:Tokens.thin)
                    Circle().fill(.white).frame(width:12,height:12).offset(x:position-6)
                    if player.dragging {
                        preview.offset(x:min(max(0,position-84),max(0,width-168)),y:-68)
                            .transition(.scale(scale:0.72,anchor:.bottom).combined(with:.opacity))
                    }
                }.frame(width:width,height:32,alignment:.leading).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { value in
                        guard f.duration>0 else { return }
                        if !player.dragging {
                            Motion.snappyPop.fire()
                            withAnimation(Motion.pop) { player.dragging = true }
                        }
                        let cursor = min(max(0,value.location.x/width),1)*duration
                        let match = marks.first { abs(cursor-$0.id)*width/duration <= 4 }
                        if let match, marker != match.id { Motion.magneticTick.fire() }
                        marker = match?.id
                        if let marker { withAnimation(Motion.tick) { point = marker } } else { point = cursor }
                        let second = point.rounded()
                        if second != requested { requested = second; player.thumbnail(point) }
                    }.onEnded { _ in
                        guard player.dragging else { return }
                        player.seek(point)
                        player.thumbnail(nil)
                        marker = nil; requested = nil
                        withAnimation(Motion.pop) { player.dragging = false }
                    })
            }.frame(height:32)
            Text("-"+clockText(f.duration-current))
        }.font(Ink.mono)
    }
    private var preview: some View {
        ZStack(alignment:.bottom) {
            if let image = player.thumb {
                Image(uiImage:image).resizable().scaledToFill().frame(width:168,height:95).clipped()
            } else { ProgressView().frame(width:168,height:95) }
            let chapter = marks.last { $0.id <= point }?.name ?? ""
            Text(clockText(point)+" "+chapter).lineLimit(1).font(Ink.mono).padding(5).bubble().padding(4)
        }.frame(width:168,height:95).pane(14)
            .overlay(alignment:.bottom) { Image(systemName:"arrowtriangle.down.fill").font(.caption2).offset(y:10) }
    }
}

struct Countdown: View {
    @ObservedObject var player: Playback
    private var f: Frame { player.frame }
    private var remaining: Double { f.duration-f.position }
    var body: some View {
        Group {
            if let intro = player.intro, !player.skipped, intro.contains(f.position), f.position-intro.lowerBound < 5 {
                Button { player.skipIntro() } label: {
                    HStack {
                        Text("跳过片头").font(Ink.card)
                        ring(1-(f.position-intro.lowerBound)/5)
                    }.padding(.horizontal,16).frame(height:44).bubble().shimmer()
                }.transition(.move(edge:.trailing).combined(with:.scale(scale:0.86)))
                    .onAppear { Motion.snappyPop.fire() }
            } else if let next = player.item.next, let ep = next.episode, !player.nextCancelled,
                      remaining <= 25, remaining > 0, f.duration > 0 {
                HStack(spacing:8) {
                    Artwork(movie:next.movie,wide:true,overrideURL:ep.still_url).frame(width:70,height:48).continuous(12)
                    VStack(alignment:.leading,spacing:8) {
                        Text("即将播放 第 \(ep.number) 集").font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.8)
                        Button("取消") { withAnimation(Motion.pop) { player.nextCancelled = true } }.font(Ink.mono).foregroundStyle(Ink.secondary)
                    }
                    Button { player.store.playing = next } label: { ring(remaining/25) }
                }.frame(width:228,height:76).pane(24)
                    .overlay { RoundedRectangle(cornerRadius:24,style:.continuous).stroke(Ink.prism,lineWidth:1).allowsHitTesting(false) }
                    .transition(.move(edge:.trailing).combined(with:.scale(scale:0.86))).onAppear { Motion.snappyPop.fire() }
            }
        }.animation(Motion.pop,value:remaining <= 25)
            .animation(Motion.pop,value:player.intro?.contains(f.position))
    }
    private func ring(_ fraction: Double) -> some View {
        ZStack {
            Circle().stroke(Ink.dim,lineWidth:2)
            Circle().trim(from:0,to:min(1,max(0,fraction))).stroke(Ink.cyan,style:StrokeStyle(lineWidth:2,lineCap:.round))
                .rotationEffect(.degrees(-90)).shadow(color:Ink.cyan,radius:3)
            Image(systemName:"play.fill").font(.caption2)
        }.frame(width:28,height:28)
    }
}
