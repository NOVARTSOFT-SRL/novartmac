import Foundation

/// One container or Homebrew service.
public struct DevService: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case container, homebrew }
    public var kind: Kind
    /// Container id or formula name.
    public var id: String
    public var name: String
    public var detail: String
    public var running: Bool
    /// Compose project and the service name inside it.
    public var project: String?
    public var service: String?
    /// Deleted by Docker when it stops, or made by `compose run`: it can't be started again.
    public var temporary = false
    /// Docker's own word: running, paused, restarting, exited…
    public var state = ""
    /// For example "Up 2 hours".
    public var status = ""
    public var image = ""
    /// The full container name.
    public var fullName = ""
    public var ports: [Port] = []
    /// Addresses that Traefik serves for this container, or its own port on this Mac.
    public var links: [Web] = []

    public struct Port: Codable, Hashable, Sendable {
        /// Text, because Docker also writes ranges such as "8000-8010".
        public var host: String
        public var container: String
        public var text: String { host + "→" + container }
    }
    public struct Web: Codable, Hashable, Sendable {
        public var title: String
        public var url: URL
    }
    /// By name, because the id changes each time Docker creates the container again.
    public var homeKey: String { "container/" + (project.map { $0 + "/" + (service ?? fullName) } ?? fullName) }
    public var unhealthy: Bool { status.contains("(unhealthy)") }

    /// What a container is for, so each one can have a fitting icon.
    public enum Role: CaseIterable, Sendable { case data, database, cache, proxy, mail, logs, docker, documents, dashboard, tools, search, queue, storage, metrics, ai, code, website, other }
    /// Guessed from the name and then from the image: a dashboard is often served by a plain nginx.
    public var role: Role {
        for text in [name.lowercased(), image.lowercased()] {
            if let match = Self.roles.first(where: { $0.1.contains(where: text.contains) }) { return match.0 }
        }
        return links.isEmpty ? .other : .website
    }
    /// In this order: "mongo-express" shows data, "mongo" is the database.
    private static let roles: [(Role, [String])] = [
        (.data, ["phpmyadmin", "dbgate", "adminer", "pgadmin", "mongo-express", "redisinsight", "redis-commander", "cloudbeaver", "metabase"]),
        (.metrics, ["grafana", "prometheus", "influx", "uptime", "netdata", "jaeger", "exporter"]),
        (.logs, ["dozzle", "loki", "logstash", "fluent", "logs"]),
        (.dashboard, ["dashboard", "homepage", "homarr", "heimdall", "dashy", "homer"]),
        (.docker, ["portainer", "registry", "watchtower", "dockge"]),
        (.proxy, ["traefik", "haproxy", "envoy", "proxy", "caddy", "gateway", "tunnel", "cloudflared"]),
        (.mail, ["mail", "smtp"]),
        (.documents, ["pdf", "paperless", "gotenberg", "office", "docs"]),
        (.tools, ["it-tools", "cyberchef", "tools"]),
        (.search, ["elastic", "opensearch", "meili", "typesense", "solr", "kibana"]),
        (.queue, ["rabbit", "kafka", "nats", "queue", "worker", "celery", "beanstalk"]),
        (.storage, ["minio", "nextcloud", "seaweed", "storage", "sftp"]),
        (.ai, ["ollama", "open-webui", "qdrant", "weaviate", "chroma", "n8n"]),
        (.cache, ["redis", "valkey", "memcached", "keydb", "dragonfly"]),
        (.database, ["mysql", "mariadb", "postgres", "postgis", "mongo", "mssql", "couchdb", "cassandra", "clickhouse", "timescale", "database"]),
        (.code, ["gitea", "gitlab", "jenkins", "code-server", "sonarqube"]),
        (.website, ["wordpress", "nginx", "httpd", "apache", "ghost", "drupal", "strapi"]),
    ]

    public func matches(_ filter: String) -> Bool {
        ([name, fullName, image, project ?? "", state] + ports.map(\.text) + links.map(\.title)).contains { $0.localizedCaseInsensitiveContains(filter) }
    }
}

extension DevService {
    public init(kind: Kind, id: String, name: String, detail: String, running: Bool) {
        self.init(kind: kind, id: id, name: name, detail: detail, running: running, project: nil)
    }
}

/// What one switch controls: a Compose project, a single container or a Homebrew service.
public struct DevGroup: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var project: String?
    public var services: [DevService]

    /// Names the project, or the single container, in the list of what the home page hides.
    public var homeKey: String { project.map { "project/" + $0 } ?? services[0].homeKey }
    public var kind: DevService.Kind { services[0].kind }
    public var runningCount: Int { services.filter(\.running).count }
    public var running: Bool { runningCount > 0 }
    public var detail: String {
        guard project != nil else { return services[0].detail }
        let total = services.count
        if runningCount == 0 { return total == 1 ? "1 container, off" : "\(total) containers, off" }
        return runningCount == total ? (total == 1 ? "1 container running" : "All \(total) containers running") : "\(runningCount) of \(total) containers running"
    }
}

/// What "Stop Dev Services" turned off, so exactly that can be started again.
public struct StoppedServices: Codable, Equatable, Sendable {
    public struct Container: Codable, Equatable, Sendable {
        public var id: String
        public var project: String?
        public var service: String?
    }
    public var containers: [Container] = []
    public var homebrew: [String] = []
    public var docker = false
    public init() {}
    public init(_ services: [DevService], docker: Bool) {
        let stopped = services.filter { $0.running && !$0.temporary }
        containers = stopped.filter { $0.kind == .container }.map { Container(id: $0.id, project: $0.project, service: $0.service) }
        homebrew = stopped.filter { $0.kind == .homebrew }.map(\.id)
        self.docker = docker
    }
    public var isEmpty: Bool { containers.isEmpty && homebrew.isEmpty && !docker }

    /// Docker commands that start the containers. Compose knows the order inside a project, for example the database first.
    public var startCommands: [[String]] {
        let projects = Dictionary(grouping: containers.filter { $0.project != nil && $0.service != nil }, by: { $0.project! })
        let single = containers.filter { $0.project == nil || $0.service == nil }.map(\.id)
        return projects.sorted { $0.key < $1.key }.map { DevServices.composeStart($0.key, Array(Set($0.value.map { $0.service! })).sorted()) }
            + (single.isEmpty ? [] : [["start"] + single])
    }
}

/// Reads the output of the `docker` and `brew` tools and builds their commands.
public enum DevServices {
    public static let listCommand = ["ps", "--all", "--no-trunc", "--format", "{{json .}}"]
    /// Lists the ids of containers that Docker deletes when they stop.
    public static func temporaryCommand(_ ids: [String]) -> [String] { ["inspect", "--format", "{{if .HostConfig.AutoRemove}}{{.Id}}{{end}}"] + ids }
    public static func composeStart(_ project: String, _ services: [String] = []) -> [String] { ["compose", "--project-name", project, "start"] + services }
    public static func composeStop(_ project: String) -> [String] { ["compose", "--project-name", project, "stop"] }

    /// One JSON object per line.
    public static func containers(_ text: String, temporary: Set<String>) -> [DevService] {
        let all = text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        // Traefik itself may be published on another port than 80, and then the addresses need it.
        let proxy = all.first { ($0["Image"] as? String ?? "").contains("traefik") && $0["State"] as? String == "running" }.map { ports($0["Ports"] as? String ?? "") } ?? []
        return all.compactMap { item in
            func value(_ key: String) -> String { item[key] as? String ?? "" }
            let id = value("ID"), name = value("Names"), state = value("State"), status = value("Status")
            // Containers of the Kubernetes in Docker Desktop belong to Kubernetes.
            guard !id.isEmpty, !name.hasPrefix("k8s_") else { return nil }
            let labels = labels(value("Labels"))
            let running = ["running", "restarting", "paused"].contains(state)
            let oneoff = labels["com.docker.compose.oneoff"]?.lowercased() == "true"
            // Finished one-time containers have nothing to switch on.
            if oneoff && !running { return nil }
            let project = labels["com.docker.compose.project"].flatMap { $0.isEmpty ? nil : $0 }
            var service = DevService(kind: .container, id: id, name: project.map { short(name, $0) } ?? name, detail: detail(status, state: state) ?? value("Image"), running: running,
                                     project: project, service: labels["com.docker.compose.service"], temporary: oneoff || temporary.contains(id))
            service.state = state
            service.status = status
            service.image = value("Image")
            service.fullName = name
            service.ports = ports(value("Ports"))
            service.links = traefik(labels, proxy: proxy)
            if service.links.isEmpty, let port = service.ports.first(where: { Int($0.host) != nil && !notWeb.contains($0.container) }) {
                let address = port.host == "80" ? "localhost" : "localhost:" + port.host
                service.links = [.init(title: address, url: URL(string: "http://" + address)!)]
            }
            return service
        }
    }

    /// Compose names are "project-service-1"; inside its project "service" is enough.
    static func short(_ name: String, _ project: String) -> String {
        guard name.hasPrefix(project + "-") else { return name }
        let rest = String(name.dropFirst(project.count + 1))
        let base = rest.hasSuffix("-1") ? String(rest.dropLast(2)) : rest
        return base.isEmpty ? name : base
    }

    /// Databases and other ports that a browser can't open.
    private static let notWeb: Set<String> = ["22", "25", "53", "443", "1025", "1433", "1521", "1883", "2181", "3306", "4222", "5432", "5672", "6379", "9092", "9300", "11211", "27017", "33060"]

    /// "0.0.0.0:3000->3000/tcp, [::]:3000->3000/tcp, 9000/tcp": the last one isn't mapped to this Mac.
    static func ports(_ text: String) -> [DevService.Port] {
        var list: [DevService.Port] = []
        for match in text.matches(of: #/(?:^|[:\s])(\d+(?:-\d+)?)->(\d+(?:-\d+)?)\/\w+/#) {
            let port = DevService.Port(host: String(match.1), container: String(match.2))
            if !list.contains(port) { list.append(port) }
        }
        return list
    }

    /// Docker joins labels with commas, and the values may contain commas too. A piece without its own "name=" continues the previous value.
    static func labels(_ text: String) -> [String: String] {
        var result: [String: String] = [:], last: String?
        for piece in text.split(separator: ",", omittingEmptySubsequences: false) {
            if let match = piece.wholeMatch(of: #/([A-Za-z0-9][A-Za-z0-9._\/@-]*)=((?s).*)/#) {
                last = String(match.1)
                result[last!] = String(match.2)
            } else if let last { result[last]! += "," + piece }
        }
        return result
    }

    /// The names in Host(`…`) of every HTTP router. HostRegexp and HostSNI aren't addresses.
    static func traefik(_ labels: [String: String], proxy: [DevService.Port]) -> [DevService.Web] {
        guard labels["traefik.enable"]?.lowercased() != "false" else { return [] }
        var list: [DevService.Web] = []
        for (key, rule) in labels.sorted(by: { $0.key < $1.key }) {
            guard let match = key.wholeMatch(of: #/traefik\.http\.routers\.(.+)\.rule/#.ignoresCase()) else { continue }
            let router = "traefik.http.routers.\(match.1)."
            let entry = labels[router + "entrypoints"]?.lowercased() ?? ""
            let tls = labels.contains { $0.key.hasPrefix(router + "tls") && $0.value.lowercased() != "false" }
            let secure = tls || entry.contains("websecure") || entry.contains("https")
            let port = proxy.first { $0.container == (secure ? "443" : "80") }?.host
            let suffix = port.flatMap { $0 == (secure ? "443" : "80") || Int($0) == nil ? nil : ":" + $0 } ?? ""
            for call in rule.matches(of: #/\bHost\(([^)]*)\)/#) {
                for name in call.1.matches(of: #/[`"']([^`"']+)[`"']/#) {
                    let host = String(name.1)
                    guard let url = URL(string: (secure ? "https://" : "http://") + host + suffix), url.host != nil else { continue }
                    if let i = list.firstIndex(where: { $0.title == host + suffix }) {
                        // The same address with and without a certificate: the secure one is enough.
                        if secure { list[i].url = url }
                    } else { list.append(.init(title: host + suffix, url: url)) }
                }
            }
        }
        return list
    }

    /// Only what deserves attention; otherwise the image name says more.
    private static func detail(_ text: String, state: String) -> String? {
        if state == "restarting" { return "Keeps restarting" }
        if state == "paused" { return "Paused" }
        if text.contains("(unhealthy)") { return "Running, but not healthy" }
        if text.contains("health: starting") { return "Starting…" }
        return nil
    }

    public static func homebrew(_ data: Data) -> [DevService] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let status = item["status"] as? String ?? "none"
            return DevService(kind: .homebrew, id: name, name: name, detail: status == "error" ? "Stopped with an error" : "Homebrew service",
                              running: status == "started" || status == "scheduled")
        }
    }

    /// Containers that run now, in the order of their groups. Inside a project the ones with an address come first.
    /// `hidden` holds the home keys of projects and containers to leave out.
    public static func running(_ groups: [DevGroup], hidden: Set<String> = []) -> [DevService] {
        groups.filter { $0.kind == .container && !hidden.contains($0.homeKey) }.flatMap { group in
            let on = group.services.filter { $0.running && !hidden.contains($0.homeKey) }
            return on.filter { !$0.links.isEmpty } + on.filter(\.links.isEmpty)
        }
    }

    /// Projects first, then single containers, then Homebrew. The order never depends on the state, so a row doesn't move when it is switched.
    public static func groups(_ services: [DevService]) -> [DevGroup] {
        func sorted(_ list: [DevGroup]) -> [DevGroup] { list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        let containers = services.filter { $0.kind == .container }
        let projects = Dictionary(grouping: containers.filter { $0.project != nil }, by: { $0.project! }).map { name, list in
            DevGroup(id: "project/" + name, name: name, project: name, services: list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
        let single = containers.filter { $0.project == nil }.map { DevGroup(id: "container/" + $0.id, name: $0.name, services: [$0]) }
        let brew = services.filter { $0.kind == .homebrew }.map { DevGroup(id: "homebrew/" + $0.id, name: $0.name, services: [$0]) }
        return sorted(projects) + sorted(single) + sorted(brew)
    }
}
