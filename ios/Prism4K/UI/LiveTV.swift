import SwiftUI
import UIKit

/// 16:9 frosted-glass live TV card. The logo is centered with scaledToFit so
/// channel artwork is never cropped into a giant red/white strip; channels
/// without artwork get a crisp colored wordmark tile.
struct LiveChannelCard: View {
    @EnvironmentObject var app: Cinema
    let channel: LiveChannel
    var width: CGFloat = 238
    @State private var logo: UIImage?

    private var tint: Color {
        let palette = [Color(rgb:0x2563EB),Color(rgb:0x7C3AED),Color(rgb:0xF97316),Color(rgb:0x0D9488),Color(rgb:0xE11D48),Color(rgb:0xCA8A04)]
        let sum = channel.id.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 9973 }
        return palette[sum % palette.count]
    }
    private var wordmark: String {
        let name = channel.name
        if name.uppercased().hasPrefix("CCTV") { return String(name.prefix(6)).uppercased() }
        let cleaned = name.replacingOccurrences(of:"卫视",with:"").replacingOccurrences(of:"频道",with:"")
            .replacingOccurrences(of:"高清",with:"")
        return String((cleaned.isEmpty ? name:cleaned).prefix(4))
    }
    var body: some View {
        Button {
            Motion.cinemaStage.fire()
            app.playLive(channel)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius:20,style:.continuous)
                    .fill(LinearGradient(colors:[tint.opacity(0.58),Color(rgb:0x0A0F1C).opacity(0.94)],startPoint:.topLeading,endPoint:.bottomTrailing))
                RoundedRectangle(cornerRadius:20,style:.continuous).fill(.ultraThinMaterial.opacity(0.35))
                Circle().strokeBorder(.white.opacity(0.10),lineWidth:14).frame(width:150).offset(x:82,y:-38)
                if let logo {
                    Image(uiImage:logo).resizable().scaledToFit().frame(maxWidth:width*0.56,maxHeight:width*0.30)
                        .padding(.horizontal,14).padding(.bottom,12)
                } else {
                    Text(wordmark).font(.system(size:26,weight:.black,design:.rounded))
                        .minimumScaleFactor(0.55).lineLimit(1)
                        .foregroundStyle(.white)
                        .padding(.horizontal,14).padding(.vertical,7)
                        .background(tint.opacity(0.72),in:RoundedRectangle(cornerRadius:12,style:.continuous))
                        .overlay(RoundedRectangle(cornerRadius:12,style:.continuous).strokeBorder(.white.opacity(0.28),lineWidth:0.7))
                        .shadow(color:tint.opacity(0.55),radius:10)
                        .padding(.bottom,12)
                }
                VStack {
                    HStack {
                        HStack(spacing:5) {
                            Pulse()
                            Text("LIVE").font(.system(size:9,weight:.black,design:.rounded)).tracking(1)
                        }.padding(.horizontal,8).frame(height:20)
                            .background(Ink.black.opacity(0.46),in:Capsule())
                        Spacer()
                        if channel.lineCount > 1 {
                            Text("\(channel.lineCount) 条线路").font(.system(size:9,weight:.bold)).padding(.horizontal,7).frame(height:20)
                                .background(Ink.black.opacity(0.40),in:Capsule())
                        }
                    }
                    Spacer()
                    HStack(alignment:.bottom) {
                        Text(channel.name).font(.system(size:14,weight:.bold)).lineLimit(1).minimumScaleFactor(0.75)
                        Spacer(minLength:4)
                        Text(channel.group).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                    }
                }.padding(11)
            }
            .frame(width:width,height:width*9/16)
            .clipShape(RoundedRectangle(cornerRadius:20,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:20,style:.continuous).strokeBorder(Ink.rim,lineWidth:0.7))
            .shadow(color:Color.black.opacity(0.42),radius:12,y:8)
        }.buttonStyle(.plain)
            .accessibilityElement(children:.combine)
            .accessibilityLabel("\(channel.name) · \(channel.subtitle)")
            .accessibilityIdentifier("liveChannel")
            .task(id:channel.logoURL?.absoluteString) {
                logo = nil
                guard let url = channel.logoURL, let scheme = url.scheme?.lowercased(),
                      scheme == "https" || scheme == "http" else { return }
                let key = "live-"+(channel.logoURL?.absoluteString ?? "")+channel.name
                logo = try? await ArtworkCache.shared.channel(url,key)
            }
    }
}

struct LiveTVBand: View {
    let channels: [LiveChannel]
    var body: some View {
        if !channels.isEmpty {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("实时电视直播").font(Ink.section)
                    Spacer()
                    Text("\(channels.count) 个频道 · 已去重合并").font(.caption).foregroundStyle(Ink.secondary)
                }.padding(.horizontal,20)
                ScrollView(.horizontal) {
                    LazyHStack(spacing:12) {
                        ForEach(channels) { channel in
                            LiveChannelCard(channel:channel,width:236)
                        }
                    }.padding(.horizontal,20)
                }.scrollIndicators(.hidden)
            }
        }
    }
}

struct LiveTVHall: View {
    @EnvironmentObject var app: Cinema
    let channels: [LiveChannel]
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            ForEach(LiveChannelGuide.grouped(channels)) { group in
                VStack(alignment:.leading,spacing:10) {
                    HStack(spacing:8) {
                        Text(group.title).font(.headline)
                        Text("\(group.items.count)").font(.caption.bold()).foregroundStyle(Ink.cyan)
                            .padding(.horizontal,7).frame(height:20).background(Ink.cyan.opacity(0.12),in:Capsule())
                    }.padding(.horizontal,2)
                    LazyVGrid(columns:[GridItem(.flexible(),spacing:10),GridItem(.flexible(),spacing:10)],spacing:12) {
                        ForEach(group.items) { channel in
                            GeometryReader { geo in
                                LiveChannelCard(channel:channel,width:geo.size.width)
                            }.aspectRatio(16/9,contentMode:.fit)
                        }
                    }
                }
            }
        }
    }
}
