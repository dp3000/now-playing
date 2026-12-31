use crate::history::History;
use std::{fs, io, path::PathBuf};

pub struct Store {
    root: PathBuf,
    _lock: fs::File,
}

impl Store {
    pub fn open(root: PathBuf) -> io::Result<Self> {
        let mut builder = fs::DirBuilder::new();
        #[cfg(unix)]
        std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
        builder.recursive(true).create(&root)?;
        let lock = fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .open(root.join("monitor.lock"))?;
        lock.try_lock()
            .map_err(|_| io::Error::other("History is open in another window."))?;
        Ok(Self { root, _lock: lock })
    }

    pub fn load(&self) -> io::Result<History> {
        match fs::File::open(self.root.join("history.json")) {
            Ok(file) => Ok(serde_json::from_reader(file)?),
            Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(History::default()),
            Err(err) => Err(err),
        }
    }

    pub fn save(&self, history: &History) -> io::Result<()> {
        let mut tmp = tempfile::NamedTempFile::new_in(&self.root)?;
        serde_json::to_writer(&mut tmp, history)?;
        tmp.as_file().sync_all()?;
        tmp.persist(self.root.join("history.json"))?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn single_writer_and_recovery() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path().to_owned()).unwrap();
        assert!(Store::open(dir.path().to_owned()).is_err());
        store.save(&store.load().unwrap()).unwrap();
        fs::write(dir.path().join("history.json"), b"oops").unwrap();
        assert!(store.load().is_err());
        store.save(&History::default()).unwrap();
        assert!(store.load().is_ok());
    }
}
