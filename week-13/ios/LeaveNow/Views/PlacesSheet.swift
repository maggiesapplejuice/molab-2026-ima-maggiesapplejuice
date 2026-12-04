import MapKit
import SwiftUI

/// Your places on a map. Most appear by themselves from your calendar; routes are found automatically.
struct PlacesSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Place?
    @State private var adding = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    map
                    Caption("\(state.places.count) place\(state.places.count == 1 ? "" : "s")")
                    VStack(spacing: 10) {
                        ForEach(state.places.sorted { ($0.isHome ? 0 : 1, $0.name) < ($1.isHome ? 0 : 1, $1.name) }) { p in
                            Button { editing = p } label: { PlaceRow(place: p) }.buttonStyle(.plain)
                        }
                    }
                    HStack(alignment: .center, spacing: 10) {
                        BlueberrySketch(animated: false).frame(width: 48, height: 50)
                        Text("Places from your calendar are added automatically. Add one yourself for somewhere you go often.")
                            .font(.app(13)).foregroundStyle(Theme.ink.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    PillButton(title: "Add a place", systemImage: "plus") { adding = true }
                        .frame(maxWidth: .infinity)
                }
                .padding(20)
            }
            .background(GraphPaper())
            .navigationTitle("Places")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { PlaceDetail(place: $0).textCase(.lowercase) }
            .sheet(isPresented: $adding) { AddPlaceSheet().textCase(.lowercase) }
        }
        .preferredColorScheme(.light)
    }

    private var map: some View {
        Map {
            ForEach(state.places.filter { $0.lat != nil }) { p in
                Annotation(p.name, coordinate: .init(latitude: p.lat!, longitude: p.lng!)) {
                    Circle().fill(p.isHome ? Theme.lime : Theme.pink).frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Theme.ink.opacity(0.7), lineWidth: 2))
                        .shadow(color: p.isHome ? Theme.lime : Theme.pink, radius: 8)
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .frame(height: 260)
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
    }
}

private struct PlaceRow: View {
    @EnvironmentObject var state: AppState
    var place: Place
    @State private var route: PlaceRoute?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: place.isHome ? "house.fill" : (place.auto == true ? "calendar" : "mappin"))
                .font(.app(16, .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 40, height: 40)
                .background(Circle().fill(place.isHome ? Theme.lime : Theme.lilac))
            VStack(alignment: .leading, spacing: 3) {
                Text(place.name).font(.app(16, .semibold)).foregroundStyle(Theme.ink)
                Text(place.address.isEmpty ? "No address" : place.address).font(.app(12))
                    .foregroundStyle(Theme.ink.opacity(0.6)).lineLimit(1)
            }
            Spacer()
            if let route, !place.isHome {
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 2) {
                        if route.walkOnly { Image(systemName: "figure.walk").foregroundStyle(Theme.ink) }
                        ForEach(Array((route.lines ?? []).enumerated()), id: \.offset) { _, ls in
                            LineBullet(line: ls.first ?? "", size: 20)
                        }
                    }
                    Text("\(route.estimateS / 60) min").font(.app(12).monospacedDigit()).foregroundStyle(Theme.ink.opacity(0.7))
                }
            }
        }
        .padding(14)
        .scribbleBox(.rounded(24))
        .task(id: place.id) {
            if !place.isHome { route = try? await APIClient.shared.placeRoutes(place.id).first }
        }
    }
}

/// One place: how you get there, how long inside, rename, delete.
struct PlaceDetail: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    var place: Place
    @State private var name = ""
    @State private var insideMin: Double = 0
    @State private var routes: [PlaceRoute] = []
    @State private var changingHome = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TextField("Name", text: $name)
                        .font(.display(40)).foregroundStyle(Theme.ink)
                    Text(current.address).font(.app(15)).foregroundStyle(Theme.ink.opacity(0.65))

                    if place.isHome {
                        PillButton(title: "Change home address", systemImage: "house") { changingHome = true }
                    } else {
                        GlowCard(colors: [Theme.pink.opacity(0.6), Theme.violet.opacity(0.4)]) {
                            VStack(alignment: .leading, spacing: 10) {
                                Caption("Door to where you need to be")
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    DotMatrixText(text: clock(insideMin), dot: 7)
                                    Text("inside").font(.app(12)).foregroundStyle(Theme.ink.opacity(0.7))
                                }
                                TickRuler(value: $insideMin, range: 0...10, step: 0.25, accent: Theme.pink)
                                Text("Lobby, elevator, hallways. Added to every trip here.")
                                    .font(.app(12)).foregroundStyle(Theme.ink.opacity(0.6))
                            }
                        }
                        if !routes.isEmpty {
                            Caption("How you'll usually go")
                            VStack(spacing: 10) {
                                ForEach(Array(routes.enumerated()), id: \.offset) { _, r in RouteRow(route: r) }
                            }
                            Text("We compare these live every time and picks the one that lets you leave latest.")
                                .font(.app(13)).foregroundStyle(Theme.ink.opacity(0.55))
                        }
                        Button("Delete place", role: .destructive) {
                            Task {
                                try? await APIClient.shared.deletePlace(place.id)
                                await state.refreshAll()
                                dismiss()
                            }
                        }
                        .padding(.top, 10)
                    }
                }
                .padding(22)
            }
            .background(GraphPaper())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
            .sheet(isPresented: $changingHome) { AddPlaceSheet(makingHome: true).textCase(.lowercase) }
        }
        .preferredColorScheme(.light)
        .onAppear {
            name = place.name
            insideMin = Double(place.insideTimeS) / 60
        }
        .task { routes = (try? await APIClient.shared.placeRoutes(place.id)) ?? [] }
    }

    private func clock(_ m: Double) -> String {
        let s = Int((m * 60).rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The place as it is now (it may have changed, e.g. a new home address, since this sheet opened).
    private var current: Place {
        if place.isHome, let h = state.home { return h }
        return state.places.first { $0.id == place.id } ?? place
    }

    private func save() {
        let p = current
        let input = PlaceInput(name: name, isHome: p.isHome, lat: p.lat, lng: p.lng, address: p.address,
                               keywords: p.keywords, insideTimeS: Int(insideMin * 60))
        Task {
            _ = try? await APIClient.shared.savePlace(input, id: p.id)
            await state.refreshAll()
            dismiss()
        }
    }
}

private struct RouteRow: View {
    var route: PlaceRoute
    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                if route.walkOnly {
                    Image(systemName: "figure.walk").font(.app(18, .semibold)).foregroundStyle(Theme.ink)
                }
                ForEach(Array(route.legs.enumerated()), id: \.offset) { i, leg in
                    if i > 0 { Image(systemName: "chevron.right").font(.app(11)).foregroundStyle(Theme.ink.opacity(0.5)) }
                    ForEach((route.lines?[safe: i] ?? leg.routeIds).prefix(3), id: \.self) { LineBullet(line: $0, size: 22) }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(route.walkOnly ? "Walk" : route.legs.map { $0.originName ?? "" }.joined(separator: " → "))
                    .font(.app(14, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text("walk \(route.accessWalkS / 60) min to the train").font(.app(12)).foregroundStyle(Theme.ink.opacity(0.55))
                    .opacity(route.walkOnly ? 0 : 1)
            }
            Spacer()
            Text("~\(route.estimateS / 60) min").font(.app(15, .semibold).monospacedDigit())
                .foregroundStyle(Theme.ink)
        }
        .padding(14)
        .scribbleBox(.rounded(22))
    }
}

/// Search for a place (or a new home).
struct AddPlaceSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    var makingHome = false
    @StateObject private var search = AddressSearch()
    @State private var problem: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(makingHome ? "New home" : "Add a place").font(.display(40)).foregroundStyle(Theme.ink)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                    TextField("", text: $search.query, prompt: Text("Address or name").foregroundStyle(Theme.dim))
                    .font(.app(18))
                        .foregroundStyle(Theme.ink)
                }
                .padding(.horizontal, 18).frame(height: 54)
                .scribbleBox(.capsule)
                ForEach(search.results, id: \.self) { r in
                    Button {
                        Task { await pick(r) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title).foregroundStyle(Theme.ink)
                            Text(r.subtitle).font(.app(12)).foregroundStyle(Theme.dim)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .scribbleBox(.rounded(20))
                    }
                    .buttonStyle(.plain)
                    .disabled(working)
                }
                if working { ProgressView().tint(Theme.ink).frame(maxWidth: .infinity) }
                if let problem { Text(problem).font(.app(13)).foregroundStyle(Theme.red) }
                Spacer()
            }
            .padding(22)
            .background(GraphPaper())
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .preferredColorScheme(.light)
    }

    private func pick(_ r: MKLocalSearchCompletion) async {
        working = true
        problem = nil
        defer { working = false }
        var found = await Geo.resolve(r)
        if found == nil { found = await Geo.lookUp([r.title, r.subtitle].filter { !$0.isEmpty }.joined(separator: ", "), near: nil) }
        guard let hit = found else {
            problem = "couldn't pin that one on the map. try adding the zip code."
            return
        }
        if makingHome {
            await state.saveHome(lat: hit.lat, lng: hit.lng, address: hit.address)
        } else {
            _ = try? await APIClient.shared.savePlace(
                PlaceInput(name: hit.name, lat: hit.lat, lng: hit.lng, address: hit.address,
                           keywords: [hit.name], insideTimeS: 0), id: nil)
        }
        await state.refreshAll()
        dismiss()
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
