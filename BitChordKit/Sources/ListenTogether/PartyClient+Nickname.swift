import BitChordCore
import Foundation

extension PartyClient {

    // MARK: - Joining

    public var nickname: String { store.nickname }
    public func setNickname(_ value: String) { store.setNickname(value) }

    public func canJoin() async -> Bool {
        await identityProvider?.partyIdentity() != nil
    }

    /// Creates a party on the idle server, falling back to the default server when the
    /// custom one is unreachable (transport outage or 5xx — never a 4xx).
    public func createParty(
        nickname: String? = nil, maxMembers: Int = PartyLimits.defaultMaxMembers, autoplayEnabled: Bool = true
    ) async -> Result<String, PartyClientError> {
        let primary = PartyServerConfig.resolveHttpBase(
            storedIdleServer, defaultServer: store.defaultServer)
        do {
            let code = try await doCreateOnServer(
                primary, nickname: nickname, maxMembers: maxMembers, autoplayEnabled: autoplayEnabled)
            return .success(code)
        } catch {
            var failure = error
            if PartyServerConfig.normalizeServerBase(primary) != store.defaultServer,
                Self.isEligibleForFallback(error)
            {
                DebugLog.w(Self.logCategory, "createParty failed on custom server, falling back to default")
                let fallback = PartyServerConfig.resolveHttpBase(
                    store.defaultServer, defaultServer: store.defaultServer)
                do {
                    let code = try await doCreateOnServer(
                        fallback, nickname: nickname, maxMembers: maxMembers, autoplayEnabled: autoplayEnabled)
                    return .success(code)
                } catch {
                    failure = error
                }
            }
            let wrapped = failure as? PartyClientError ?? PartyClientError.transport(failure)
            updateState { $0.error = wrapped.displayMessage }
            return .failure(wrapped)
        }
    }

    func doCreateOnServer(
        _ serverBase: String, nickname: String?, maxMembers: Int, autoplayEnabled: Bool,
        identity: PartyIdentity? = nil
    ) async throws -> String {
        let who: PartyIdentity?
        if let identity { who = identity } else { who = await identityProvider?.partyIdentity() }
        guard let who else {
            throw PartyClientError(code: "not_signed_in", message: "Sign in to listen together.")
        }
        guard !serverBase.isEmpty else {
            throw PartyClientError(code: "no_server", message: "Set the party server address first.")
        }
        let name =
            nickname?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? who.displayName
        let scoped = try who.scoped(to: serverBase, credentials: store.vault.credentials)
        let membership: PartyMembership = try await post(
            "\(serverBase)/api/parties",
            body: PartyJoinRequest(
                userId: scoped.userId, deviceId: scoped.deviceId, displayName: name,
                avatarUrl: who.avatarUrl, maxMembers: maxMembers, autoplayEnabled: autoplayEnabled))
        commitMembership(serverBase: serverBase, membership: membership)
        connect()
        return membership.code
    }

    /// Joins a party on the idle server. IDLE only: use `switchParty` for deep-link
    /// transitions while already live in a party.
    public func joinParty(code: String, nickname: String? = nil) async -> Result<String, PartyClientError> {
        let target = PartyServerConfig.resolveHttpBase(
            storedIdleServer, defaultServer: store.defaultServer)
        do {
            return .success(try await doJoinOnServer(target, code: code, nickname: nickname))
        } catch let failure as PartyClientError {
            DebugLog.w(Self.logCategory, "could not enter a party: \(failure.code)")
            updateState { $0.error = failure.displayMessage }
            return .failure(failure)
        } catch {
            let wrapped = PartyClientError.transport(error)
            updateState { $0.error = wrapped.displayMessage }
            return .failure(wrapped)
        }
    }

    func doJoinOnServer(
        _ serverBase: String, code: String, nickname: String?,
        identity: PartyIdentity? = nil
    ) async throws -> String {
        let who: PartyIdentity?
        if let identity { who = identity } else { who = await identityProvider?.partyIdentity() }
        guard let who else {
            throw PartyClientError(code: "not_signed_in", message: "Sign in to listen together.")
        }
        guard !serverBase.isEmpty else {
            throw PartyClientError(code: "no_server", message: "Set the party server address first.")
        }
        let cleaned = PartyCode.normalize(code)
        guard cleaned.count == PartyLimits.codeLength, PartyCode.isValid(cleaned) else {
            throw PartyClientError(code: "bad_code", message: "A party code is six letters or digits.")
        }
        try refuseIfRecentlyKicked(cleaned)
        let name =
            nickname?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? who.displayName
        let scoped = try who.scoped(to: serverBase, credentials: store.vault.credentials)
        let membership: PartyMembership = try await post(
            "\(serverBase)/api/parties/\(cleaned)/join",
            body: PartyJoinRequest(
                userId: scoped.userId, deviceId: scoped.deviceId, displayName: name, avatarUrl: who.avatarUrl))
        commitMembership(serverBase: serverBase, membership: membership)
        connect()
        return membership.code
    }

    func commitMembership(serverBase: String, membership: PartyMembership) {
        activeServerBase = serverBase
        token = membership.token
        store.saveMembership(server: serverBase, code: membership.code, token: membership.token)
        clock.reset()
        storedState = PartySessionState(
            code: membership.code,
            you: membership.you,
            members: membership.party.members,
            maxMembers: membership.party.maxMembers,
            hostOnlyControl: membership.party.hostOnlyControl,
            playback: membership.party.playback,
            queue: membership.party.queue,
            connection: .connecting)
        yieldState()
    }

    // MARK: - Deep-link switching

    /// Transactionally transitions to an invite target: the target `/join` is attempted
    /// before the current party or the persisted server preference is touched, so a failed
    /// target leaves the current party untouched. Strictly contacts the target server and
    /// never queries idle fallback. (Ports `ListenTogether.switchPartyWithRecovery`.)
    public func switchParty(
        targetServer: String, targetCode: String, nickname: String? = nil
    ) async
        -> PartySwitchResult
    {
        guard let who = await identityProvider?.partyIdentity() else {
            let message = "Sign in to listen together."
            if let code = storedState.code { return .targetFailedRecovered(partyCode: code, targetError: message) }
            return .targetFailedNoParty(targetError: message)
        }
        guard case .valid(let normTarget) = PartyServerConfig.parseAndNormalizeServerUrl(targetServer) else {
            let message = "Target server address is invalid."
            if let code = storedState.code { return .targetFailedRecovered(partyCode: code, targetError: message) }
            return .targetFailedNoParty(targetError: message)
        }
        let targetBase = PartyServerConfig.resolveHttpBase(normTarget, defaultServer: store.defaultServer)
        guard !targetBase.isEmpty else {
            let message = "Target server address is invalid or missing."
            if let code = storedState.code { return .targetFailedRecovered(partyCode: code, targetError: message) }
            return .targetFailedNoParty(targetError: message)
        }
        let cleaned = PartyCode.normalize(targetCode)
        guard PartyCode.isValid(cleaned) else {
            let message = "A party code is six letters or digits."
            if let code = storedState.code { return .targetFailedRecovered(partyCode: code, targetError: message) }
            return .targetFailedNoParty(targetError: message)
        }
        if store.isKickedOut(of: cleaned) {
            let refusal = "Couldn’t let you in — you’ve recently been kicked out of this party."
            if let code = storedState.code { return .targetFailedRecovered(partyCode: code, targetError: refusal) }
            return .targetFailedNoParty(targetError: refusal)
        }

        let oldServer =
            activeServerBase
            ?? PartyServerConfig.resolveHttpBase(
                store.customServer, defaultServer: store.defaultServer)
        let oldCode = storedState.code
        let oldToken = token

        let name =
            nickname?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? who.displayName
        let attempt: PartyMembership
        do {
            let scoped = try who.scoped(to: targetBase, credentials: store.vault.credentials)
            attempt = try await post(
                "\(targetBase)/api/parties/\(cleaned)/join",
                body: PartyJoinRequest(
                    userId: scoped.userId, deviceId: scoped.deviceId, displayName: name, avatarUrl: who.avatarUrl))
        } catch let failure as PartyClientError {
            DebugLog.w(Self.logCategory, "failed to join target party: \(failure.code)")
            if let code = oldCode {
                return .targetFailedRecovered(partyCode: code, targetError: failure.displayMessage)
            }
            return .targetFailedNoParty(targetError: failure.displayMessage)
        } catch {
            let wrapped = PartyClientError.transport(error)
            if let code = oldCode {
                return .targetFailedRecovered(partyCode: code, targetError: wrapped.displayMessage)
            }
            return .targetFailedNoParty(targetError: wrapped.displayMessage)
        }

        // Commit: the target join succeeded. Release the old slot asynchronously,
        // drop the old socket, and move authority to the target.
        if let oldCode, let oldToken, oldServer != targetBase || oldCode != attempt.code {
            let server = oldServer
            let oldCount = oldCode
            let oldTrack = oldToken
            Task { await self.releaseSlotOnServer(server: server, code: oldCount, token: oldTrack) }
        }
        socketTask?.cancel()
        socketTask = nil
        webSocket?.cancel()
        webSocket = nil
        activeServerBase = targetBase
        store.setCustomServer(normTarget)
        commitMembership(serverBase: targetBase, membership: attempt)
        connect()
        await refreshServerHealth()
        return .success(partyCode: attempt.code)
    }

    /// Gives up this device's slot. The party carries on without it.
    public func leaveParty() async {
        let code = storedState.code
        let held = token
        let server =
            activeServerBase
            ?? PartyServerConfig.resolveHttpBase(
                storedIdleServer, defaultServer: store.defaultServer)
        socketTask?.cancel()
        socketTask = nil
        webSocket?.cancel()
        webSocket = nil
        clock.reset()
        token = nil
        activeServerBase = nil
        store.clearMembership()
        storedState = PartySessionState()
        storedAwaitingStart = false
        yieldState()
        if let code, let held {
            await releaseSlotOnServer(server: server, code: code, token: held)
        }
    }
}
