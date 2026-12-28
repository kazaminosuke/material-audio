// SPDX-License-Identifier: GPL-3.0-or-later
//
// YouTube Music library collections for LibraryStore: album and playlist saves,
// artist subscriptions, the library's albums and artists, the signed-in watch
// history, the account's name, typed search history and the pages of a long
// playlist loaded after its first page is shown.

#include "library/LibraryStore.h"

#include "app/ErrorCenter.h"
#include "app/Settings.h"
#include "library/YoutubeCards.h"
#include "spotify/SpotifyError.h"

#include <QCollator>
#include <QJsonArray>
#include <QJsonObject>
#include <QLoggingCategory>
#include <QPointer>

#include <algorithm>
#include <utility>

namespace swiftify {

Q_DECLARE_LOGGING_CATEGORY(lcLibrary)

namespace {

constexpr int kRecentSearchLimit = 20;
constexpr int kCollectionPageLimit = 40;

Artist youtubeArtistCard(const QJsonObject &value)
{
    Artist artist = Artist::fromJson(value);
    if (artist.uri.isEmpty() && !artist.id.isEmpty()) artist.uri = QStringLiteral("youtube:artist:") + artist.id;
    return artist;
}

QString cleanTerm(const QString &term)
{
    QString clean = term.simplified();
    if (clean.size() > 256) clean.truncate(256);
    return clean;
}

} // namespace

void LibraryStore::initCollections()
{
    m_libraryAlbums = new AlbumListModel(this);
    m_libraryArtists = new ArtistListModel(this);
    m_displayedPlaylists = new PlaylistListModel(this);
    m_playHistory = new SongListModel(this);
    m_podcastShows = new PlaylistListModel(this);
    m_podcastEpisodes = new SongListModel(this);
    m_podcastEpisodes->setCollection(QStringLiteral("podcast:hub"), QStringLiteral("Podcasts"));
    m_libraryPodcasts = new PlaylistListModel(this);
    m_currentPodcastEpisodes = new SongListModel(this);
    m_searchPodcasts = new PlaylistListModel(this);
    if (m_settings->saveSearchHistory()) m_recentSearches = m_settings->recentSearches();
    connect(this, &LibraryStore::destinationChanged, this, &LibraryStore::collectionStateChanged);
    connect(this, &LibraryStore::selectedPlaylistChanged, this, &LibraryStore::collectionStateChanged);
    connect(m_settings, &Settings::saveSearchHistoryChanged, this, [this] {
        if (!m_settings->saveSearchHistory() && !m_recentSearches.isEmpty()) {
            m_recentSearches.clear();
            emit recentSearchesChanged();
        }
    });
}

void LibraryStore::resetCollections()
{
    clearDetailCollectionState();
    m_collectionWrites.clear();
    m_libraryAlbumList.clear();
    m_libraryArtistList.clear();
    m_libraryPodcastList.clear();
    m_podcastShowList.clear();
    m_podcastEpisodeList.clear();
    m_podcastsCursor.clear();
    m_currentPodcastCursor.clear();
    m_hasLoadedLibraryAlbums = m_hasLoadedLibraryArtists = false;
    m_hasLoadedPodcasts = m_hasLoadedLibraryPodcasts = false;
    setLoading(m_loadingLibraryAlbums, false);
    setLoading(m_loadingLibraryArtists, false);
    setLoading(m_loadingPlayHistory, false);
    setLoading(m_loadingArtistReleases, false);
    setLoading(m_playlistPagesLoading, false);
    setLoading(m_loadingPodcasts, false);
    setLoading(m_loadingMorePodcasts, false);
    setLoading(m_loadingPodcast, false);
    setLoading(m_loadingMorePodcastEpisodes, false);
    m_podcastLoad.cancel();
    m_playHistory->clear();
    m_podcastShows->setItems({});
    m_podcastEpisodes->clear();
    m_libraryPodcasts->setItems({});
    m_currentPodcastEpisodes->clear();
    if (m_searchPodcasts) m_searchPodcasts->setItems({});
    m_accountHandle.clear();
    refreshCollectionViews();
    emit collectionStateChanged();
    emit podcastsStateChanged();
}

void LibraryStore::clearDetailCollectionState()
{
    m_albumSaved.reset();
    m_albumFacts.clear();
    m_artistSubscribed.reset();
    m_podcastSaved.reset();
    m_currentPodcastCursor.clear();
    m_artistInfo = {};
    emit collectionStateChanged();
    emit podcastsStateChanged();
}

void LibraryStore::applyAlbumDetails(const QJsonObject &result)
{
    const QJsonValue saved = result.value(QStringLiteral("saved"));
    if (saved.isBool() && m_youtubeSignedIn) m_albumSaved = saved.toBool();
    else m_albumSaved.reset();
    const QString category = result.value(QStringLiteral("category")).toString();
    QStringList facts;
    if (category == QLatin1StringView("single")) facts.append(tr("Single"));
    else if (category == QLatin1StringView("ep")) facts.append(tr("EP"));
    else if (category == QLatin1StringView("album")) facts.append(tr("Album"));
    const QString year = result.value(QStringLiteral("year")).toString().trimmed();
    if (!year.isEmpty() && year.size() <= 16) facts.append(year);
    m_albumFacts = facts.join(QStringLiteral("  •  "));
    if (m_destination.page == Page::Album) {
        QList<Artist> parsedArtists;
        QStringList names;
        const QJsonArray artistArray = result.value(QStringLiteral("artistItems")).isArray()
            ? result.value(QStringLiteral("artistItems")).toArray()
            : result.value(QStringLiteral("artists")).toArray();
        for (const QJsonValue &entry : artistArray) {
            const Artist artist = youtubeArtistCard(entry.toObject());
            if (!artist.name.isEmpty()) names.append(artist.name);
            if (artist.isValid()) parsedArtists.append(artist);
        }
        bool changed = false;
        if (!parsedArtists.isEmpty() && m_destination.album.artistItems != parsedArtists) {
            m_destination.album.artistItems = parsedArtists;
            changed = true;
        }
        if (m_destination.album.artists.isEmpty() && !names.isEmpty()) {
            m_destination.album.artists = names.join(QStringLiteral(", "));
            changed = true;
        }
        if (changed) emit browseDetailsChanged();
    }
    emit collectionStateChanged();
}

void LibraryStore::applyArtistDetails(const QJsonObject &result)
{
    ArtistInfo info;
    info.subscribers = result.value(QStringLiteral("subscribers")).toString().left(64);
    info.songsPlaylistId = result.value(QStringLiteral("songsPlaylistID")).toString();
    info.videosPlaylistId = result.value(QStringLiteral("videosPlaylistID")).toString();
    info.albumsParams = result.value(QStringLiteral("albumsParams")).toString();
    info.singlesParams = result.value(QStringLiteral("singlesParams")).toString();
    m_artistInfo = info;
    const QJsonValue subscribed = result.value(QStringLiteral("subscribed"));
    if (subscribed.isBool() && m_youtubeSignedIn) m_artistSubscribed = subscribed.toBool();
    else m_artistSubscribed.reset();
    emit collectionStateChanged();
}

// --- saves and subscriptions -------------------------------------------------------

bool LibraryStore::canSaveSelectedPlaylist() const
{
    if (!m_youtubeMusic || !m_youtubeSignedIn || m_destination.page != Page::Playlist) return false;
    const Playlist playlist = selectedPlaylist();
    const QString id = playlist.id;
    return playlist.isYoutubeMusic() && !playlist.youtubeOwned && !id.isEmpty() && id != QLatin1StringView("LM")
        && !id.startsWith(QLatin1StringView("MPRE"));
}

bool LibraryStore::selectedPlaylistSaved() const
{
    const QString id = selectedPlaylistId();
    return !id.isEmpty() && std::any_of(m_playlistList.cbegin(), m_playlistList.cend(), [&id](const Playlist &item) {
        return item.id == id;
    });
}

void LibraryStore::toggleCurrentAlbumSaved()
{
    if (!m_youtubeSignedIn || m_destination.page != Page::Album || !m_albumSaved) return;
    const QString id = m_destination.album.id;
    if (id.isEmpty() || m_collectionWrites.contains(id)) return;
    detach(runCollectionWrite(*m_albumSaved ? QStringLiteral("albumUnsave") : QStringLiteral("albumSave"), id,
                              !*m_albumSaved, m_youtubeGeneration));
}

void LibraryStore::toggleSelectedPlaylistSaved()
{
    if (!canSaveSelectedPlaylist()) return;
    const QString id = selectedPlaylistId();
    if (m_collectionWrites.contains(id)) return;
    const bool saved = selectedPlaylistSaved();
    detach(runCollectionWrite(saved ? QStringLiteral("playlistUnsave") : QStringLiteral("playlistSave"), id, !saved,
                              m_youtubeGeneration));
}

void LibraryStore::toggleCurrentArtistSubscribed()
{
    if (!m_youtubeSignedIn || m_destination.page != Page::Artist || !m_artistSubscribed) return;
    const QString id = m_destination.artist.id;
    if (id.isEmpty() || m_collectionWrites.contains(id)) return;
    detach(runCollectionWrite(*m_artistSubscribed ? QStringLiteral("artistUnsubscribe")
                                                  : QStringLiteral("artistSubscribe"),
                              id, !*m_artistSubscribed, m_youtubeGeneration));
}

QCoro::Task<> LibraryStore::runCollectionWrite(QString operation, QString id, bool desired, quint64 generation)
{
    const QPointer<LibraryStore> owner(this);
    m_collectionWrites.insert(id);
    emit collectionStateChanged();
    const bool album = operation.startsWith(QLatin1StringView("album"));
    const bool artist = operation.startsWith(QLatin1StringView("artist"));
    const bool podcast = operation.startsWith(QLatin1StringView("podcast"));
    try {
        const QJsonObject result = co_await youtubePage({{QStringLiteral("operation"), operation},
                                                         {QStringLiteral("id"), id}});
        if (!owner || generation != m_youtubeGeneration) co_return;
        m_collectionWrites.remove(id);
        const QJsonValue confirmed = result.value(QStringLiteral("confirmed"));
        if (confirmed.isBool() && !confirmed.toBool()) {
            // the write was accepted but a fresh read still shows the old state:
            // show what the service shows instead of what was asked for
            m_errors->show(tr("YouTube Music accepted the change, but does not show it yet. Refresh later to check."));
        } else if (album && m_destination.page == Page::Album && m_destination.album.id == id) {
            m_albumSaved = desired;
        } else if (artist && m_destination.page == Page::Artist && m_destination.artist.id == id) {
            m_artistSubscribed = desired;
        } else if (podcast && m_destination.page == Page::Podcast && m_destination.playlistId == id) {
            m_podcastSaved = desired;
        }
        // the library lists are read again rather than edited here, so they show
        // the service's order and the change is confirmed by an independent read
        if (album) {
            m_hasLoadedLibraryAlbums = false;
            if (page() == Page::Albums || desired || !m_libraryAlbumList.isEmpty()) {
                detach(loadLibraryCollection(true, generation));
            }
        } else if (artist) {
            m_hasLoadedLibraryArtists = false;
            if (page() == Page::Artists || !m_libraryArtistList.isEmpty()) {
                detach(loadLibraryCollection(false, generation));
            }
        } else if (podcast) {
            m_hasLoadedLibraryPodcasts = false;
            detach(loadLibraryPodcasts(generation));
        } else {
            detach(loadPlaylists());
        }
        emit collectionStateChanged();
    } catch (const Cancelled &) {
        if (owner) {
            m_collectionWrites.remove(id);
            emit collectionStateChanged();
        }
    } catch (const SpotifyError &error) {
        if (!owner || generation != m_youtubeGeneration) co_return;
        m_collectionWrites.remove(id);
        emit collectionStateChanged();
        reportError(QStringLiteral("YouTube Music %1").arg(operation),
                    album ? tr("Could not change the album in your library. %1").arg(error.message())
                    : artist ? tr("Could not change the subscription. %1").arg(error.message())
                             : tr("Could not change the playlist in your library. %1").arg(error.message()));
    }
}

// --- artist pages ------------------------------------------------------------------

void LibraryStore::showArtistAllSongs()
{
    showArtistPlaylist(m_artistInfo.songsPlaylistId, tr("%1: All Songs").arg(m_destination.artist.name));
}

void LibraryStore::showArtistAllVideos()
{
    showArtistPlaylist(m_artistInfo.videosPlaylistId, tr("%1: All Videos").arg(m_destination.artist.name));
}

void LibraryStore::showArtistPlaylist(QString id, QString name)
{
    if (m_destination.page != Page::Artist || id.isEmpty()) return;
    Playlist playlist;
    playlist.id = std::move(id);
    if (playlist.id.startsWith(QLatin1StringView("VL"))) playlist.id.remove(0, 2);
    playlist.uri = QStringLiteral("youtube:playlist:") + playlist.id;
    playlist.name = std::move(name);
    playlist.ownerName = m_destination.artist.name;
    playlist.artworkUrl = m_destination.artist.artworkUrl;
    selectPlaylist(playlist);
}

void LibraryStore::loadAllArtistReleases()
{
    if (m_destination.page != Page::Artist || m_loadingArtistReleases || !currentArtistHasMoreReleases()) return;
    detach(runArtistReleases(m_destination.artist, m_artistInfo, m_youtubeGeneration));
}

QCoro::Task<> LibraryStore::runArtistReleases(Artist artist, ArtistInfo info, quint64 generation)
{
    const QPointer<LibraryStore> owner(this);
    setLoading(m_loadingArtistReleases, true);
    QList<Album> releases;
    bool failed = false;
    for (const QString &params : {info.albumsParams, info.singlesParams}) {
        if (params.isEmpty()) continue;
        try {
            const QJsonObject result = co_await youtubePage({{QStringLiteral("operation"), QStringLiteral("artistReleases")},
                                                             {QStringLiteral("id"), artist.id},
                                                             {QStringLiteral("params"), params}});
            if (!owner || generation != m_youtubeGeneration) co_return;
            const QList<Album> page = youtubeCards<Album>(result.value(QStringLiteral("items")).toArray(), youtubeAlbum);
            for (const Album &album : page) {
                if (std::none_of(releases.cbegin(), releases.cend(), [&](const Album &other) { return other.id == album.id; })) {
                    releases.append(album);
                }
            }
        } catch (const Cancelled &) {
            if (owner) setLoading(m_loadingArtistReleases, false);
            co_return;
        } catch (const SpotifyError &error) {
            if (!owner || generation != m_youtubeGeneration) co_return;
            failed = true;
            qCWarning(lcLibrary).noquote() << "loading releases:" << error.message();
        }
    }
    setLoading(m_loadingArtistReleases, false);
    if (m_destination.page != Page::Artist || m_destination.artist.id != artist.id) co_return;
    if (failed && releases.isEmpty()) {
        m_errors->show(tr("Could not load all releases."));
        co_return;
    }
    // the shelves' cards come first only when the full list lacks them
    QList<Album> merged = releases;
    for (const Album &album : m_artistAlbums->items()) {
        if (std::none_of(merged.cbegin(), merged.cend(), [&](const Album &other) { return other.id == album.id; })) {
            merged.append(album);
        }
    }
    m_artistAlbums->setItems(merged);
    m_artistInfo.releasesComplete = !failed;
    emit collectionStateChanged();
}

// --- library albums, artists and playlists -----------------------------------------

void LibraryStore::showLibraryAlbums()
{
    cancelDetailLoads();
    navigate({Page::Albums});
    if (m_youtubeSignedIn && !m_hasLoadedLibraryAlbums && !m_loadingLibraryAlbums) {
        detach(loadLibraryCollection(true, m_youtubeGeneration));
    }
}

void LibraryStore::showLibraryArtists()
{
    cancelDetailLoads();
    navigate({Page::Artists});
    if (m_youtubeSignedIn && !m_hasLoadedLibraryArtists && !m_loadingLibraryArtists) {
        detach(loadLibraryCollection(false, m_youtubeGeneration));
    }
}

void LibraryStore::refreshLibraryCollections()
{
    if (!m_youtubeSignedIn) return;
    switch (page()) {
    case Page::Albums:
        if (!m_loadingLibraryAlbums) detach(loadLibraryCollection(true, m_youtubeGeneration));
        break;
    case Page::Artists:
        if (!m_loadingLibraryArtists) detach(loadLibraryCollection(false, m_youtubeGeneration));
        break;
    case Page::History:
        if (!m_loadingPlayHistory) detach(loadPlayHistory(m_youtubeGeneration));
        break;
    default:
        if (!m_loadingPlaylists) detach(loadPlaylists());
        break;
    }
}

QCoro::Task<> LibraryStore::loadLibraryCollection(bool albums, quint64 generation)
{
    const QPointer<LibraryStore> owner(this);
    bool &loading = albums ? m_loadingLibraryAlbums : m_loadingLibraryArtists;
    if (loading) co_return;
    setLoading(loading, true);
    try {
        QJsonObject request {{QStringLiteral("operation"),
                              albums ? QStringLiteral("libraryAlbums") : QStringLiteral("libraryArtists")}};
        const QJsonArray rows = co_await youtubePages(request, {}, kCollectionPageLimit);
        if (!owner || generation != m_youtubeGeneration) co_return;
        bool &flag = albums ? m_loadingLibraryAlbums : m_loadingLibraryArtists;
        if (albums) {
            m_libraryAlbumList = youtubeCards<Album>(rows, youtubeAlbum);
            m_hasLoadedLibraryAlbums = true;
        } else {
            m_libraryArtistList = youtubeCards<Artist>(rows, youtubeArtistCard);
            m_hasLoadedLibraryArtists = true;
        }
        setLoading(flag, false);
        refreshCollectionViews();
    } catch (const Cancelled &) {
        if (owner) setLoading(albums ? m_loadingLibraryAlbums : m_loadingLibraryArtists, false);
    } catch (const SpotifyError &error) {
        if (!owner || generation != m_youtubeGeneration) co_return;
        setLoading(albums ? m_loadingLibraryAlbums : m_loadingLibraryArtists, false);
        reportError(QStringLiteral("Loading library collection"),
                    albums ? tr("Could not load your albums. %1").arg(error.message())
                           : tr("Could not load your artists. %1").arg(error.message()));
    }
}

void LibraryStore::setCollectionFilter(const QString &filter)
{
    if (m_collectionFilter == filter) return;
    m_collectionFilter = filter;
    refreshCollectionViews();
    emit collectionViewChanged();
}

void LibraryStore::setCollectionSort(int sort)
{
    sort = std::clamp(sort, 0, 2);
    if (m_collectionSort == sort) return;
    m_collectionSort = sort;
    refreshCollectionViews();
    emit collectionViewChanged();
}

void LibraryStore::refreshCollectionViews()
{
    const SongQuery query(m_collectionFilter);
    QCollator collator;
    collator.setCaseSensitivity(Qt::CaseInsensitive);
    collator.setNumericMode(true);
    const auto matches = [this, &query](std::initializer_list<QString> fields) {
        return query.isEmpty() || query.matchesAny(fields, m_foldCache);
    };

    QList<Album> albums;
    for (const Album &album : m_libraryAlbumList) {
        if (matches({album.name, album.artists})) albums.append(album);
    }
    if (m_collectionSort == 1) {
        std::stable_sort(albums.begin(), albums.end(), [&](const Album &a, const Album &b) {
            return collator.compare(a.name, b.name) < 0;
        });
    } else if (m_collectionSort == 2) {
        std::stable_sort(albums.begin(), albums.end(), [&](const Album &a, const Album &b) {
            const int byArtist = collator.compare(a.artists, b.artists);
            return byArtist != 0 ? byArtist < 0 : collator.compare(a.name, b.name) < 0;
        });
    }
    m_libraryAlbums->setItems(albums);

    QList<Artist> artists;
    for (const Artist &artist : m_libraryArtistList) {
        if (matches({artist.name})) artists.append(artist);
    }
    if (m_collectionSort != 0) {
        std::stable_sort(artists.begin(), artists.end(), [&](const Artist &a, const Artist &b) {
            return collator.compare(a.name, b.name) < 0;
        });
    }
    m_libraryArtists->setItems(artists);

    QList<Playlist> playlists;
    for (const Playlist &playlist : m_playlistList) {
        if (matches({playlist.name, playlist.ownerName, playlist.description})) playlists.append(playlist);
    }
    if (m_collectionSort == 1) {
        std::stable_sort(playlists.begin(), playlists.end(), [&](const Playlist &a, const Playlist &b) {
            return collator.compare(a.name, b.name) < 0;
        });
    } else if (m_collectionSort == 2) {
        std::stable_sort(playlists.begin(), playlists.end(), [&](const Playlist &a, const Playlist &b) {
            const int byOwner = collator.compare(a.ownerName, b.ownerName);
            return byOwner != 0 ? byOwner < 0 : collator.compare(a.name, b.name) < 0;
        });
    }
    m_displayedPlaylists->setItems(playlists);
}

// --- watch history -----------------------------------------------------------------

void LibraryStore::showPlayHistory()
{
    cancelDetailLoads();
    navigate({Page::History});
    if (m_youtubeSignedIn && !m_loadingPlayHistory) detach(loadPlayHistory(m_youtubeGeneration));
}

QCoro::Task<> LibraryStore::loadPlayHistory(quint64 generation)
{
    const QPointer<LibraryStore> owner(this);
    setLoading(m_loadingPlayHistory, true);
    try {
        const QJsonObject result = co_await youtubePage({{QStringLiteral("operation"), QStringLiteral("history")}});
        if (!owner || generation != m_youtubeGeneration) co_return;
        m_playHistory->setSongs(youtubeSongs(result.value(QStringLiteral("items")).toArray()));
        setLoading(m_loadingPlayHistory, false);
    } catch (const Cancelled &) {
        if (owner) setLoading(m_loadingPlayHistory, false);
    } catch (const SpotifyError &error) {
        if (!owner || generation != m_youtubeGeneration) co_return;
        setLoading(m_loadingPlayHistory, false);
        reportError(QStringLiteral("Loading history"), tr("Could not load your history. %1").arg(error.message()));
    }
}

bool LibraryStore::canRemoveFromPlayHistory(const Song &song) const
{
    return m_youtubeSignedIn && !song.historyToken.isEmpty() && !m_collectionWrites.contains(song.historyToken);
}

void LibraryStore::removeFromPlayHistory(const Song &song)
{
    if (!canRemoveFromPlayHistory(song)) return;
    detach(runHistoryRemove(song, m_youtubeGeneration));
}

QCoro::Task<> LibraryStore::runHistoryRemove(Song song, quint64 generation)
{
    const QPointer<LibraryStore> owner(this);
    m_collectionWrites.insert(song.historyToken);
    emit collectionStateChanged();
    try {
        co_await youtubePage({{QStringLiteral("operation"), QStringLiteral("historyRemove")},
                              {QStringLiteral("token"), song.historyToken}});
        if (!owner || generation != m_youtubeGeneration) co_return;
        m_collectionWrites.remove(song.historyToken);
        m_playHistory->removeAll([&song](const Song &row) { return row.instanceId == song.instanceId; });
        emit collectionStateChanged();
        // read again: the service decides what the history holds afterwards
        detach(loadPlayHistory(generation));
    } catch (const Cancelled &) {
        // the row's remove action comes back only once QML hears of it
        if (owner && m_collectionWrites.remove(song.historyToken)) emit collectionStateChanged();
    } catch (const SpotifyError &error) {
        if (!owner || generation != m_youtubeGeneration) co_return;
        m_collectionWrites.remove(song.historyToken);
        emit collectionStateChanged();
        reportError(QStringLiteral("Removing from history"),
                    tr("Could not remove the song from your history. %1").arg(error.message()));
    }
}

// --- account -----------------------------------------------------------------------

QCoro::Task<> LibraryStore::loadYoutubeAccount(quint64 generation)
{
    const QPointer<LibraryStore> owner(this);
    try {
        const QJsonObject result = co_await youtubePage({{QStringLiteral("operation"), QStringLiteral("account")}});
        if (!owner || generation != m_youtubeGeneration || !m_youtubeSignedIn) co_return;
        Profile profile;
        profile.displayName = result.value(QStringLiteral("name")).toString().left(256);
        profile.artworkUrl = QUrl(result.value(QStringLiteral("photoURL")).toString());
        // no account id is exposed; the name only labels the signed-in session
        profile.id = profile.displayName.isEmpty() ? QString() : QStringLiteral("youtube");
        m_accountHandle = result.value(QStringLiteral("handle")).toString().left(128);
        setProfile(profile);
    } catch (const Cancelled &) {
    } catch (const SpotifyError &error) {
        if (owner) qCInfo(lcLibrary).noquote() << "account details unavailable:" << error.message();
    }
}

// --- typed search history ----------------------------------------------------------

void LibraryStore::recordRecentSearch(const QString &term)
{
    if (!m_settings->saveSearchHistory() || m_settings->historyPaused()) return;
    const QString clean = cleanTerm(term);
    if (clean.isEmpty() || searchIsLink() || searchIsCatchphrase()) return;
    QStringList terms = m_recentSearches;
    terms.removeIf([&clean](const QString &other) { return other.compare(clean, Qt::CaseInsensitive) == 0; });
    terms.prepend(clean);
    if (terms.size() > kRecentSearchLimit) terms = terms.mid(0, kRecentSearchLimit);
    if (terms == m_recentSearches) return;
    m_recentSearches = terms;
    m_settings->setRecentSearches(terms);
    emit recentSearchesChanged();
}

void LibraryStore::commitSearch()
{
    recordRecentSearch(m_searchQuery);
}

void LibraryStore::useRecentSearch(const QString &term)
{
    const QString clean = cleanTerm(term);
    if (clean.isEmpty()) return;
    setSearchQuery(clean);
    recordRecentSearch(clean);
}

void LibraryStore::removeRecentSearch(const QString &term)
{
    if (m_recentSearches.removeAll(term) == 0) return;
    m_settings->setRecentSearches(m_recentSearches);
    emit recentSearchesChanged();
}

void LibraryStore::clearRecentSearches()
{
    if (m_recentSearches.isEmpty()) return;
    m_recentSearches.clear();
    m_settings->setRecentSearches({});
    emit recentSearchesChanged();
}

// --- long playlists ------------------------------------------------------------------

QCoro::Task<> LibraryStore::appendPlaylistPages(Playlist playlist, QJsonObject request, int loadedCount, CancelToken token)
{
    // Pages after the first are appended as they arrive, so a playlist of
    // thousands of songs can be browsed and played at once. Editing the order
    // waits until every page and occurrence id is known (canReorderPlaylist).
    const Destination target {Page::Playlist, playlist.id};
    const QPointer<LibraryStore> owner(this);
    QSet<QString> cursors;
    bool completeOrder = true;
    try {
        for (;;) {
            const QString cursor = request.value(QStringLiteral("continuation")).toString();
            if (cursor.isEmpty()) break;
            if (cursors.contains(cursor)) {
                throw SpotifyError(SpotifyError::Kind::InvalidResponse, tr("YouTube Music repeated a page."));
            }
            cursors.insert(cursor);
            const QJsonObject page = co_await youtubePage(request, token);
            if (!owner || !(m_destination == target)) co_return;
            if (!page.value(QStringLiteral("completePlaylistOrder")).toBool()) completeOrder = false;
            const QList<Song> rows = youtubeSongs(page.value(QStringLiteral("items")).toArray());
            reconcileYoutubePlaylistPage(rows, loadedCount);
            loadedCount += int(rows.size());
            request.insert(QStringLiteral("continuation"), page.value(QStringLiteral("continuation")).toString());
        }
        if (!owner || !(m_destination == target)) co_return;
        trimPlaylistSongs(loadedCount);
        if (m_youtubePlaylistOrderComplete && completeOrder) {
            QSet<QString> occurrences;
            for (const Song &song : m_playlistSongs->songs()) occurrences.insert(song.playlistItemId);
            completeOrder = !occurrences.contains(QString()) && occurrences.size() == loadedCount;
        }
        m_youtubePlaylistOrderComplete = m_youtubePlaylistOrderComplete && completeOrder;
        Playlist updated = selectedPlaylist();
        updated.songCount = loadedCount;
        recordYoutubePlaylistCount(updated.id, updated.songCount);
        m_destination.playlist = updated;
        QList<Playlist> playlists = m_playlistList;
        const auto listed = std::find_if(playlists.begin(), playlists.end(),
                                         [&](const Playlist &item) { return item.id == updated.id; });
        if (listed != playlists.end() && listed->songCount != updated.songCount) {
            listed->songCount = updated.songCount;
            setPlaylistList(playlists);
        }
        setLoading(m_playlistPagesLoading, false);
        emit selectedPlaylistChanged();
        emit playlistViewChanged();
    } catch (const Cancelled &) {
        // A newly selected destination owns its own loading flag.
        if (owner && !isCancelled(token)) setLoading(m_playlistPagesLoading, false);
    } catch (const SpotifyError &error) {
        if (!owner || isCancelled(token)) co_return;
        setLoading(m_playlistPagesLoading, false);
        if (m_destination == target) {
            trimPlaylistSongs(loadedCount);
            m_youtubePlaylistOrderComplete = false;
            emit playlistViewChanged();
            reportError(QStringLiteral("Loading more songs from \"%1\"").arg(playlist.name),
                        tr("Only part of the playlist could be loaded. %1").arg(error.message()));
        }
    }
}

// --- YouTube Music podcasts --------------------------------------------------------

void LibraryStore::showPodcasts()
{
    cancelDetailLoads();
    navigate({Page::Podcasts});
    if (!m_youtubeMusic) return;
    if (!m_hasLoadedPodcasts && !m_loadingPodcasts) {
        detach(loadPodcastsHub(m_youtubeGeneration));
    }
    if (m_youtubeSignedIn && !m_hasLoadedLibraryPodcasts) {
        detach(loadLibraryPodcasts(m_youtubeGeneration));
    }
}

void LibraryStore::refreshPodcasts()
{
    if (!m_youtubeMusic || m_loadingPodcasts) return;
    m_podcastsCursor.clear();
    emit podcastsStateChanged();
    detach(loadPodcastsHub(m_youtubeGeneration));
    if (m_youtubeSignedIn) {
        detach(loadLibraryPodcasts(m_youtubeGeneration));
    }
}

void LibraryStore::loadMorePodcasts()
{
    if (!m_youtubeMusic || m_loadingPodcasts || m_loadingMorePodcasts || m_podcastsCursor.isEmpty()) return;
    detach(loadPodcastsHub(m_youtubeGeneration, m_podcastsCursor));
}

QCoro::Task<> LibraryStore::loadPodcastsHub(quint64 generation, QString continuation)
{
    const QPointer<LibraryStore> owner(this);
    const bool more = !continuation.isEmpty();
    setLoading(more ? m_loadingMorePodcasts : m_loadingPodcasts, true);
    try {
        QJsonObject request {{QStringLiteral("operation"), QStringLiteral("podcasts")}};
        if (more) request.insert(QStringLiteral("continuation"), continuation);
        const QJsonObject result = co_await youtubePage(request);
        if (!owner || generation != m_youtubeGeneration) co_return;

        const QList<Playlist> incomingShows = youtubeCards<Playlist>(
            result.value(QStringLiteral("shows")).toArray(), youtubePodcast);
        const QList<Song> incomingEpisodes = youtubeSongs(result.value(QStringLiteral("episodes")).toArray());
        if (!more) {
            m_podcastShowList = incomingShows;
            m_podcastEpisodeList = incomingEpisodes;
        } else {
            for (const Playlist &show : incomingShows) {
                if (std::none_of(m_podcastShowList.cbegin(), m_podcastShowList.cend(),
                                 [&](const Playlist &other) { return other.id == show.id; })) {
                    m_podcastShowList.append(show);
                }
            }
            for (const Song &ep : incomingEpisodes) {
                if (std::none_of(m_podcastEpisodeList.cbegin(), m_podcastEpisodeList.cend(),
                                 [&](const Song &other) { return other.uri == ep.uri; })) {
                    m_podcastEpisodeList.append(ep);
                }
            }
        }
        m_podcastShows->setItems(m_podcastShowList);
        m_podcastEpisodes->setSongs(m_podcastEpisodeList);
        const QString next = result.value(QStringLiteral("continuation")).toString();
        m_podcastsCursor = next != continuation ? next : QString {};
        m_hasLoadedPodcasts = true;
        setLoading(more ? m_loadingMorePodcasts : m_loadingPodcasts, false);
        emit podcastsStateChanged();
    } catch (const Cancelled &) {
        if (owner) setLoading(more ? m_loadingMorePodcasts : m_loadingPodcasts, false);
    } catch (const SpotifyError &error) {
        if (!owner || generation != m_youtubeGeneration) co_return;
        setLoading(more ? m_loadingMorePodcasts : m_loadingPodcasts, false);
        reportError(QStringLiteral("Loading podcasts"), tr("Could not load podcasts. %1").arg(error.message()));
    }
}

QCoro::Task<> LibraryStore::loadLibraryPodcasts(quint64 generation)
{
    const QPointer<LibraryStore> owner(this);
    if (!m_youtubeSignedIn) co_return;
    try {
        const QJsonArray rows = co_await youtubePages(
            {{QStringLiteral("operation"), QStringLiteral("libraryPodcasts")}}, {}, kCollectionPageLimit);
        if (!owner || generation != m_youtubeGeneration) co_return;
        m_libraryPodcastList = youtubeCards<Playlist>(rows, youtubePodcast);
        m_hasLoadedLibraryPodcasts = true;
        m_libraryPodcasts->setItems(m_libraryPodcastList);
        if (m_destination.page == Page::Podcast && !m_destination.playlistId.isEmpty()) {
            const bool saved = std::any_of(m_libraryPodcastList.cbegin(), m_libraryPodcastList.cend(),
                                           [&](const Playlist &item) { return item.id == m_destination.playlistId; });
            if (!m_podcastSaved.has_value() || *m_podcastSaved != saved) {
                m_podcastSaved = saved;
                emit collectionStateChanged();
            }
        }
    } catch (const Cancelled &) {
    } catch (const SpotifyError &error) {
        if (!owner || generation != m_youtubeGeneration) co_return;
        qCWarning(lcLibrary).noquote() << "loading library podcasts:" << error.message();
    }
}

void LibraryStore::selectPodcast(const Playlist &podcast)
{
    if (podcast.id.isEmpty()) return;
    cancelDetailLoads();
    clearDetailCollectionState();
    m_errors->clear();
    Playlist target = podcast;
    if (target.uri.isEmpty()) target.uri = QStringLiteral("youtube:podcast:") + target.id;
    navigate({Page::Podcast, target.id, {}, {}, target});
    m_currentPodcastEpisodes->setCollection(QStringLiteral("podcast:") + target.id, target.name);
    m_currentPodcastEpisodes->clear();
    if (m_youtubeSignedIn) {
        m_podcastSaved = std::any_of(m_libraryPodcastList.cbegin(), m_libraryPodcastList.cend(),
                                     [&](const Playlist &item) { return item.id == target.id; });
        emit collectionStateChanged();
    }
    emit browseDetailsChanged();
    setLoading(m_loadingPodcast, true);
    detach(runPodcastLoad(target, m_podcastLoad.renew()));
}

void LibraryStore::selectPodcastById(const QString &id, const QString &title)
{
    if (id.isEmpty()) return;
    Playlist podcast;
    podcast.id = id;
    podcast.uri = QStringLiteral("youtube:podcast:") + id;
    podcast.name = title.isEmpty() ? tr("Podcast") : title;
    selectPodcast(podcast);
}

void LibraryStore::loadMorePodcastEpisodes()
{
    if (m_destination.page != Page::Podcast || m_loadingPodcast || m_loadingMorePodcastEpisodes
        || m_currentPodcastCursor.isEmpty()) {
        return;
    }
    setLoading(m_loadingMorePodcastEpisodes, true);
    detach(runPodcastLoad(m_destination.playlist, m_podcastLoad.renew(), m_currentPodcastCursor));
}

QCoro::Task<> LibraryStore::runPodcastLoad(Playlist podcast, CancelToken token, QString continuation)
{
    const QPointer<LibraryStore> owner(this);
    const Destination target {Page::Podcast, podcast.id};
    const bool more = !continuation.isEmpty();
    try {
        QJsonObject request {
            {QStringLiteral("operation"), QStringLiteral("podcast")},
            {QStringLiteral("id"), podcast.id},
        };
        if (more) request.insert(QStringLiteral("continuation"), continuation);
        const QJsonObject result = co_await youtubePage(request, token);
        if (!owner || isCancelled(token) || !(m_destination == target)) co_return;

        if (!more) {
            Playlist updated = m_destination.playlist;
            const QString title = result.value(QStringLiteral("title")).toString().trimmed();
            const QString ownerName = result.value(QStringLiteral("ownerName")).toString().trimmed();
            const QString description = result.value(QStringLiteral("description")).toString().trimmed();
            const QUrl cover(result.value(QStringLiteral("artworkURL")).toString());
            if (!title.isEmpty()) updated.name = title;
            if (!ownerName.isEmpty()) updated.ownerName = ownerName;
            if (!description.isEmpty()) updated.description = description;
            if (cover.isValid()) updated.artworkUrl = cover;
            m_destination.playlist = updated;
            m_currentPodcastEpisodes->setCollection(QStringLiteral("podcast:") + updated.id, updated.name);
            if (m_youtubeSignedIn) {
                const QJsonValue savedVal = result.value(QStringLiteral("saved"));
                if (savedVal.isBool()) {
                    m_podcastSaved = savedVal.toBool();
                } else {
                    m_podcastSaved = std::any_of(m_libraryPodcastList.cbegin(), m_libraryPodcastList.cend(),
                                                 [&](const Playlist &item) { return item.id == updated.id; });
                }
            }
            emit browseDetailsChanged();
            emit collectionStateChanged();
        }

        const QList<Song> rows = youtubeSongs(result.value(QStringLiteral("items")).toArray());
        if (!more) {
            m_currentPodcastEpisodes->setSongs(rows);
        } else {
            QList<Song> merged = m_currentPodcastEpisodes->songs();
            for (const Song &ep : rows) {
                if (std::none_of(merged.cbegin(), merged.cend(), [&](const Song &other) { return other.uri == ep.uri; })) {
                    merged.append(ep);
                }
            }
            m_currentPodcastEpisodes->setSongs(merged);
        }

        const QString next = result.value(QStringLiteral("continuation")).toString();
        m_currentPodcastCursor = next != continuation ? next : QString {};
        setLoading(more ? m_loadingMorePodcastEpisodes : m_loadingPodcast, false);
        emit podcastsStateChanged();
    } catch (const Cancelled &) {
        if (owner && !isCancelled(token)) setLoading(more ? m_loadingMorePodcastEpisodes : m_loadingPodcast, false);
    } catch (const SpotifyError &error) {
        if (!owner || isCancelled(token)) co_return;
        setLoading(more ? m_loadingMorePodcastEpisodes : m_loadingPodcast, false);
        if (m_destination == target) {
            reportError(QStringLiteral("Loading podcast"), tr("Could not load this podcast. %1").arg(error.message()));
        }
    }
    if (owner) m_podcastLoad.finish(token);
}

void LibraryStore::toggleCurrentPodcastSaved()
{
    if (!m_youtubeSignedIn || m_destination.page != Page::Podcast || !m_podcastSaved) return;
    const QString id = m_destination.playlistId;
    if (id.isEmpty() || m_collectionWrites.contains(id)) return;
    detach(runCollectionWrite(*m_podcastSaved ? QStringLiteral("podcastUnsave") : QStringLiteral("podcastSave"),
                              id, !*m_podcastSaved, m_youtubeGeneration));
}

} // namespace swiftify
